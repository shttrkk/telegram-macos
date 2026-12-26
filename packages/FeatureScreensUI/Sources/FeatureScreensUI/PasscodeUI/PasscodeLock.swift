import Foundation
import TelegramCore
import Postbox
import SwiftSignalKit
import BuildConfig
import InputDataUI
import LoomUI
import TelegramTheme
import PlatformServices

public final class PasscodeLock: PasscodeLockSession {
    let lockModel = ColdStartLockModel()
    weak var screen: LoomScreenController?
    var closeImpl: () -> Void = {}, dismissQuestion: (() -> Void)?
    var touchIdCalled = false
    let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let useTouchId: Bool
    private let legacyCheckDisposable = MetaDisposable(), deviceKeyCheckDisposable = MetaDisposable()
    private let deviceKeyRecovery = DeviceKeyRecovery(log: { Logger.shared.log("DeviceKeyRecovery", $0) })
    private var passcodeCheckGeneration: UInt64 = 0
    private let passcodeVerificationQueue = Queue(name: "PasscodeLockController.verification", qos: .userInitiated)
    private var verification: PlatformObservation?
    private let logoutImpl: () -> Signal<Bool, NoError>
    private var started = false
    private var keyObserver: NSObjectProtocol?
    public init(_ accountManager: AccountManager<TelegramAccountManagerTypes>, useTouchId: Bool, logoutImpl:@escaping()->Signal<Bool, NoError>) {
        (self.accountManager, self.useTouchId, self.logoutImpl) = (accountManager, useTouchId, logoutImpl)
        lockModel.isTouchIdVisible = useTouchId && Platform.current.userVerification.isAvailable
        checkTouchId()
    }
    private func stopChecks() {
        deviceKeyRecovery.cancel()
        deviceKeyCheckDisposable.set(nil)
        passcodeCheckGeneration &+= 1
        legacyCheckDisposable.set(nil)
    }
    private func checkDeviceKey(retrying: Bool = false, _ completion: @escaping (AppEncryptionStatus) -> Void) {
        passcodeCheckGeneration &+= 1
        let generation = passcodeCheckGeneration
        let rootPath = accountManager.basePath.nsstring.deletingLastPathComponent
        let operation = deviceKeyRecovery.loggingOutcome {
            let encryption = AppEncryptionParameters(path: rootPath)
            if retrying { encryption.retryAccess() }
            return encryption.status()
        }
        let check: Signal<AppEncryptionStatus, NoError> = deferred { .single(operation()) } |> runOn(passcodeVerificationQueue) |> deliverOnMainQueue
        deviceKeyCheckDisposable.set(check.start(next: { [weak self] status in self?.applyDeviceKeyStatus(status, generation: generation, completion) }))
    }

    private func applyDeviceKeyStatus(_ status: AppEncryptionStatus, generation: UInt64, _ completion: @escaping (AppEncryptionStatus) -> Void) {
        guard passcodeCheckGeneration == generation else { return }
        let retry = { [weak self] in
            guard let self, self.passcodeCheckGeneration == generation else { return }
            self.checkDeviceKey(retrying: true, completion)
        }
        if self.deviceKeyRecovery.handle(status, retry: retry, waiting: { [weak self] in self?.lockModel.showRecovery(.waiting, retry: { [weak self] in self?.deviceKeyRecovery.retryNow() }) }) {
            if !self.deviceKeyRecovery.isWaiting {
                self.lockModel.hideRecovery()
                self.lockModel.setVerifying(true)
            }
            return
        }
        switch status {
        case .deviceKeyUnavailable: break
        case .deviceKeyMissing, .deviceKeyMismatch, .deviceKeyDamaged: self.lockModel.showRecovery(ColdStartLock.recoveryReason(status))
        case .damaged: self.lockModel.showRecovery(.damaged, retry: retry)
        default:
            self.lockModel.hideRecovery()
            self.lockModel.setVerifying(true)
            self.lockModel.focusInput()
            completion(status)
        }
    }
    private func submitPasscode(_ passcode: String) {
        guard !lockModel.isShowingRecovery, !deviceKeyRecovery.isActive else { return }
        lockModel.setVerifying(true)
        checkDeviceKey { [weak self] _ in self?.checkNextValue(passcode) }
    }
    private func completePasscodeUnlock(_ passcode: String, encryption: AppEncryptionParameters) {
        stopChecks()
        PasscodeCredentialHooks.shared.passcodeUnlocked(passcode, encryption)
        lockModel.unlock()
    }

    private func checkNextValue(_ passcode: String) {
        passcodeCheckGeneration &+= 1
        let generation = passcodeCheckGeneration
        legacyCheckDisposable.set(nil)
        guard passcode != AppEncryptionParameters.defaultKey() else { return self.lockModel.rejectPasscode() }
        let accountManager = self.accountManager
        let rootPath = accountManager.basePath.nsstring.deletingLastPathComponent
        let check = deferred { () -> Signal<(AppEncryptionParameters, PostboxAccessChallengeData?), NoError> in
            let appEncryption = AppEncryptionParameters(path: rootPath)
            appEncryption.applyPasscode(passcode)
            if appEncryption.hasPasscode(), appEncryption.decrypt() != nil { return .single((appEncryption, nil)) }
            return accountManager.transaction { $0.getAccessChallengeData() } |> take(1) |> map { (appEncryption, $0) }
        } |> runOn(passcodeVerificationQueue) |> deliverOn(passcodeVerificationQueue) |> map { appEncryption, challenge in
            let legacyResult = challenge.map { unlockLegacyPasscode(passcode, challenge: $0, encryption: appEncryption) }
            let status: AppEncryptionStatus? = if case .rejected? = legacyResult { appEncryption.status() } else { nil }
            return (appEncryption, challenge, legacyResult, status)
        } |> deliverOnMainQueue
        legacyCheckDisposable.set(check.start(next: { [weak self] appEncryption, challenge, legacyResult, status in
            guard let self, self.passcodeCheckGeneration == generation else { return }
            if let status, [.deviceKeyUnavailable, .deviceKeyMissing, .deviceKeyMismatch, .deviceKeyDamaged, .damaged].contains(status) {
                return self.applyDeviceKeyStatus(status, generation: generation) { [weak self] _ in self?.checkNextValue(passcode) }
            }
            guard let challenge, let legacyResult else { return self.completePasscodeUnlock(passcode, encryption: appEncryption) }
            switch legacyResult {
            case .rejected: self.lockModel.rejectPasscode()
            case let .accepted(migrated):
                if migrated {
                    _ = self.accountManager.transaction { transaction in
                        if transaction.getAccessChallengeData() == challenge { transaction.setAccessChallengeData(.plaintextPassword(value: "")) }
                    }.startStandalone()
                }
                self.completePasscodeUnlock(passcode, encryption: appEncryption)
            }
        }))
    }
    func callTouchId(tryAnotherWay: Bool = false) {
        verification = Platform.current.userVerification.verify(tryAnotherWay ? .deviceOwner : .biometrics, reason: L.passcode.unlockTouchIdReason) { [weak self] result in
            guard let self else { return }
            if case .success = result {
                self.stopChecks()
                self.lockModel.unlock()
            } else if tryAnotherWay { self.checkTouchId() } else { self.callTouchId(tryAnotherWay: true) }
        }
    }

    func checkTouchId(asks: Bool = false) {
        guard useTouchId else { return }
        Platform.current.userVerification.checkAvailability { [weak self] isAvailable in
            guard let self else { return }
            self.lockModel.isTouchIdVisible = isAvailable
            guard asks, isAvailable, !self.touchIdCalled, self.keyObserver != nil, Platform.current.application.isActive else { return }
            self.callTouchId()
            self.touchIdCalled = true
        }
    }
    private func stopTouchIdObserver() {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
    }
    func disappear() {
        dismissQuestion?()
        stopChecks()
        stopTouchIdObserver()
    }

    func start() {
        guard !started else { return }
        started = true
        keyObserver = NotificationCenter.default.addObserver(forName: Platform.current.application.notification(.windowDidBecomeKey), object: nil, queue: .main, using: { [weak self] notification in
            guard let self, let window = self.screen?.window, notification.object as? PlatformWindow === window else { return }
            self.checkTouchId(asks: true)
        })
        lockModel.logoutImpl = { [weak self] in
            self?.ask(L.passcode.lockControllerEraseConfirmation, erase: L.passcode.lockControllerLogOutAndErase) { [weak self] in
                guard let self else { return }
                self.stopChecks()
                self.lockModel.setVerifying(false)
                self.logOut(self.logoutImpl(), failed: L.passcode.lockControllerEraseFailed)
            }
        }
        lockModel.touchIdImpl = { [weak self] in self?.callTouchId() }
        lockModel.onValue = { [weak self] value in self?.submitPasscode(value) }
    }
    deinit {
        deviceKeyRecovery.cancel()
        legacyCheckDisposable.dispose()
        deviceKeyCheckDisposable.dispose()
        stopTouchIdObserver()
    }
}
