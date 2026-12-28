use telegram_image_wire::wire::Writer;
use telegram_image_wire::{Format, Reply, Request};

const SLOT_SIZE: usize = 40;
const REQUEST_SIZE: usize = 184;
const ENDED_OFFSET: usize = REQUEST_SIZE;
const SLOTS_OFFSET: usize = ENDED_OFFSET + 16 * 8;
const PACKET_SIZE: usize = SLOTS_OFFSET + 16 * SLOT_SIZE;
const REPLY_HEADER_SIZE: usize = 120;

const ENCODE_PREFIX: u64 = 1;
const ENCODE_COLOR: u64 = 2;
const ENCODE_PROFILE_HEADER: u64 = 3;
const ENCODE_SLOT_COUNT: u64 = 4;
const ENCODE_SLOT: u64 = 5;

struct LeReader<'a>(&'a [u8]);

impl<'a> LeReader<'a> {
    fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
        let (chunk, rest) = self.0.split_first_chunk()?;
        self.0 = rest;
        Some(*chunk)
    }

    fn u8(&mut self) -> Option<u8> {
        Some(self.take::<1>()?[0])
    }

    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes(self.take()?))
    }

    fn i64(&mut self) -> Option<i64> {
        Some(i64::from_le_bytes(self.take()?))
    }

    fn f64(&mut self) -> Option<f64> {
        Some(f64::from_bits(u64::from_le_bytes(self.take()?)))
    }

    fn bytes(&mut self) -> Option<&'a [u8]> {
        let count = self.u32()? as usize;
        let (slice, rest) = self.0.split_at_checked(count)?;
        self.0 = rest;
        Some(slice)
    }
}

fn read_u64_at(bytes: &[u8], offset: usize) -> Option<u64> {
    Some(u64::from_ne_bytes(bytes.get(offset..offset + 8)?.try_into().ok()?))
}

fn read_u32_at(bytes: &[u8], offset: usize) -> Option<u32> {
    Some(u32::from_ne_bytes(bytes.get(offset..offset + 4)?.try_into().ok()?))
}

fn write_u64_at(bytes: &mut [u8], offset: usize, value: u64) {
    bytes[offset..offset + 8].copy_from_slice(&value.to_ne_bytes());
}

fn write_u32_at(bytes: &mut [u8], offset: usize, value: u32) {
    bytes[offset..offset + 4].copy_from_slice(&value.to_ne_bytes());
}

fn slice_range(base: &[u8], sub: &[u8]) -> Option<(u64, u64)> {
    if sub.is_empty() {
        return Some((0, 0));
    }
    let offset = (sub.as_ptr() as usize).checked_sub(base.as_ptr() as usize)?;
    if offset.checked_add(sub.len())? > base.len() {
        return None;
    }
    Some((offset as u64, sub.len() as u64))
}

#[derive(Clone, Copy, Default)]
struct WireRequest {
    max_pixel_size: i64,
    frame_index: i64,
    width: f64,
    height: f64,
    sticker_side: f64,
    scale: f64,
    background: [f64; 4],
    foreground: [f64; 4],
    session: u64,
    profile_offset: u64,
    profile_length: u64,
    ended_session_count: u64,
    slot_count: u64,
    slot_bytes: u64,
    background_count: u32,
    foreground_count: u32,
    format: u8,
    thumbnail: u8,
    transform: u8,
    incremental: u8,
    probe_only: u8,
    opaque: u8,
    gif_session: u8,
    web_p_session: u8,
    preserve_source_color_space: u8,
    preserve_source_bit_depth: u8,
    restricts_formats: u8,
    has_size: u8,
    has_sticker_side: u8,
    has_background: u8,
    has_foreground: u8,
    has_profile: u8,
}

impl WireRequest {
    fn read(bytes: &[u8]) -> Option<Self> {
        if bytes.len() != REQUEST_SIZE {
            return None;
        }
        let mut background = [0.0; 4];
        let mut foreground = [0.0; 4];
        for i in 0..4 {
            background[i] = f64::from_bits(read_u64_at(bytes, 48 + i * 8)?);
            foreground[i] = f64::from_bits(read_u64_at(bytes, 80 + i * 8)?);
        }
        Some(Self {
            max_pixel_size: read_u64_at(bytes, 0)? as i64,
            frame_index: read_u64_at(bytes, 8)? as i64,
            width: f64::from_bits(read_u64_at(bytes, 16)?),
            height: f64::from_bits(read_u64_at(bytes, 24)?),
            sticker_side: f64::from_bits(read_u64_at(bytes, 32)?),
            scale: f64::from_bits(read_u64_at(bytes, 40)?),
            background,
            foreground,
            session: read_u64_at(bytes, 112)?,
            profile_offset: read_u64_at(bytes, 120)?,
            profile_length: read_u64_at(bytes, 128)?,
            ended_session_count: read_u64_at(bytes, 136)?,
            slot_count: read_u64_at(bytes, 144)?,
            slot_bytes: read_u64_at(bytes, 152)?,
            background_count: read_u32_at(bytes, 160)?,
            foreground_count: read_u32_at(bytes, 164)?,
            format: bytes[168],
            thumbnail: bytes[169],
            transform: bytes[170],
            incremental: bytes[171],
            probe_only: bytes[172],
            opaque: bytes[173],
            gif_session: bytes[174],
            web_p_session: bytes[175],
            preserve_source_color_space: bytes[176],
            preserve_source_bit_depth: bytes[177],
            restricts_formats: bytes[178],
            has_size: bytes[179],
            has_sticker_side: bytes[180],
            has_background: bytes[181],
            has_foreground: bytes[182],
            has_profile: bytes[183],
        })
    }

    fn write(&self, out: &mut [u8]) {
        write_u64_at(out, 0, self.max_pixel_size as u64);
        write_u64_at(out, 8, self.frame_index as u64);
        write_u64_at(out, 16, self.width.to_bits());
        write_u64_at(out, 24, self.height.to_bits());
        write_u64_at(out, 32, self.sticker_side.to_bits());
        write_u64_at(out, 40, self.scale.to_bits());
        for i in 0..4 {
            write_u64_at(out, 48 + i * 8, self.background[i].to_bits());
            write_u64_at(out, 80 + i * 8, self.foreground[i].to_bits());
        }
        write_u64_at(out, 112, self.session);
        write_u64_at(out, 120, self.profile_offset);
        write_u64_at(out, 128, self.profile_length);
        write_u64_at(out, 136, self.ended_session_count);
        write_u64_at(out, 144, self.slot_count);
        write_u64_at(out, 152, self.slot_bytes);
        write_u32_at(out, 160, self.background_count);
        write_u32_at(out, 164, self.foreground_count);
        out[168..184].copy_from_slice(&[
            self.format,
            self.thumbnail,
            self.transform,
            self.incremental,
            self.probe_only,
            self.opaque,
            self.gif_session,
            self.web_p_session,
            self.preserve_source_color_space,
            self.preserve_source_bit_depth,
            self.restricts_formats,
            self.has_size,
            self.has_sticker_side,
            self.has_background,
            self.has_foreground,
            self.has_profile,
        ]);
    }

    fn write_prefix(&self, writer: &mut Writer) {
        writer.long(self.max_pixel_size);
        writer.long(self.frame_index);
        writer.byte(self.format);
        for flag in [
            self.thumbnail,
            self.transform,
            self.incremental,
            self.probe_only,
            self.opaque,
            self.gif_session,
            self.web_p_session,
            self.preserve_source_color_space,
            self.preserve_source_bit_depth,
            self.restricts_formats,
        ] {
            writer.byte(u8::from(flag != 0));
        }
        writer.optional((self.has_size != 0).then_some([self.width, self.height]), |w, [width, height]| {
            w.double(width);
            w.double(height);
        });
        writer.optional((self.has_sticker_side != 0).then_some(self.sticker_side), Writer::double);
        writer.double(self.scale);
    }

    fn write_profile_header(&self, writer: &mut Writer) {
        writer.byte(u8::from(self.has_profile != 0));
        if self.has_profile != 0 {
            writer.word32(self.profile_length as u32);
        }
    }
}

pub fn decode_request(_: u64, input: &[u8], output: &mut [u8]) -> bool {
    if output.len() < PACKET_SIZE {
        return false;
    }
    let Some(request) = Request::decode(input) else {
        return false;
    };
    let Some((profile_offset, profile_length)) =
        request.profile.map_or(Some((0, 0)), |profile| slice_range(input, profile))
    else {
        return false;
    };
    let [width, height] = request.size.unwrap_or([0.0, 0.0]);
    let mut background = [0.0; 4];
    let mut foreground = [0.0; 4];
    if let Some(values) = &request.background {
        for (slot, &value) in background.iter_mut().zip(values) {
            *slot = value;
        }
    }
    if let Some(values) = &request.foreground {
        for (slot, &value) in foreground.iter_mut().zip(values) {
            *slot = value;
        }
    }
    let slot_bytes: u64 = request.svg_slots.iter().map(|slot| slot.pixels.len() as u64).sum();
    let wire = WireRequest {
        max_pixel_size: request.max_pixel_size,
        frame_index: request.frame_index,
        width,
        height,
        sticker_side: request.sticker_side.unwrap_or(0.0),
        scale: request.scale,
        background,
        foreground,
        session: request.session,
        profile_offset,
        profile_length,
        ended_session_count: request.ended_sessions.len() as u64,
        slot_count: request.svg_slots.len() as u64,
        slot_bytes,
        background_count: request.background.as_ref().map_or(0, Vec::len) as u32,
        foreground_count: request.foreground.as_ref().map_or(0, Vec::len) as u32,
        format: request.format as u8,
        thumbnail: u8::from(request.thumbnail),
        transform: u8::from(request.transform),
        incremental: u8::from(request.incremental),
        probe_only: u8::from(request.probe_only),
        opaque: u8::from(request.opaque),
        gif_session: u8::from(request.gif_session),
        web_p_session: u8::from(request.web_p_session),
        preserve_source_color_space: u8::from(request.preserve_source_color_space),
        preserve_source_bit_depth: u8::from(request.preserve_source_bit_depth),
        restricts_formats: u8::from(request.restricts_formats),
        has_size: u8::from(request.size.is_some()),
        has_sticker_side: u8::from(request.sticker_side.is_some()),
        has_background: u8::from(request.background.is_some()),
        has_foreground: u8::from(request.foreground.is_some()),
        has_profile: u8::from(request.profile.is_some()),
    };
    wire.write(output);
    for (index, &session) in request.ended_sessions.iter().enumerate() {
        write_u64_at(output, ENDED_OFFSET + index * 8, session);
    }
    for (index, slot) in request.svg_slots.iter().enumerate() {
        let Some((offset, length)) = slice_range(input, slot.pixels) else {
            return false;
        };
        let at = SLOTS_OFFSET + index * SLOT_SIZE;
        write_u64_at(output, at, slot.width as u64);
        write_u64_at(output, at + 8, slot.height as u64);
        write_u64_at(output, at + 16, offset);
        write_u64_at(output, at + 24, length);
        write_u64_at(output, at + 32, u64::from(slot.pattern));
    }
    true
}

pub fn valid_request_options(_: u64, input: &[u8], _output: &mut [u8]) -> bool {
    let Some(wire) = WireRequest::read(input) else {
        return false;
    };
    let Some(format) = Format::from_raw(wire.format) else {
        return false;
    };
    let (Ok(slot_count), Ok(slot_bytes)) = (usize::try_from(wire.slot_count), usize::try_from(wire.slot_bytes)) else {
        return false;
    };
    let request = Request {
        max_pixel_size: wire.max_pixel_size,
        frame_index: wire.frame_index,
        format,
        thumbnail: wire.thumbnail != 0,
        transform: wire.transform != 0,
        incremental: wire.incremental != 0,
        probe_only: wire.probe_only != 0,
        opaque: wire.opaque != 0,
        gif_session: wire.gif_session != 0,
        web_p_session: wire.web_p_session != 0,
        preserve_source_color_space: wire.preserve_source_color_space != 0,
        preserve_source_bit_depth: wire.preserve_source_bit_depth != 0,
        restricts_formats: wire.restricts_formats != 0,
        size: (wire.has_size != 0).then_some([wire.width, wire.height]),
        sticker_side: (wire.has_sticker_side != 0).then_some(wire.sticker_side),
        scale: wire.scale,
        background: None,
        foreground: None,
        profile: (wire.has_profile != 0).then_some(&[][..]),
        session: wire.session,
        ended_sessions: Vec::new(),
        svg_slots: Vec::new(),
    };
    request.has_valid_options_with_slots(slot_count, slot_bytes)
}

pub fn encode_request(mode: u64, input: &[u8], output: &mut [u8]) -> bool {
    let encoded = match mode {
        ENCODE_PREFIX => (|| -> Option<Vec<u8>> {
            let wire = WireRequest::read(input)?;
            let mut writer = Writer(Vec::with_capacity(output.len()));
            wire.write_prefix(&mut writer);
            Some(writer.0)
        })(),
        ENCODE_COLOR => (|| -> Option<Vec<u8>> {
            if input.len() % 8 != 0 {
                return None;
            }
            let count = input.len() / 8;
            let mut writer = Writer(Vec::with_capacity(5 + input.len()));
            writer.byte(1);
            writer.word32(count as u32);
            for chunk in input.chunks_exact(8) {
                writer.double(f64::from_bits(u64::from_ne_bytes(chunk.try_into().ok()?)));
            }
            Some(writer.0)
        })(),
        ENCODE_PROFILE_HEADER => (|| -> Option<Vec<u8>> {
            let wire = WireRequest::read(input)?;
            let mut writer = Writer(Vec::with_capacity(5));
            wire.write_profile_header(&mut writer);
            Some(writer.0)
        })(),
        ENCODE_SLOT_COUNT => (|| -> Option<Vec<u8>> {
            let wire = WireRequest::read(input)?;
            let mut writer = Writer(Vec::with_capacity(4));
            writer.word32(wire.slot_count as u32);
            Some(writer.0)
        })(),
        ENCODE_SLOT => (|| -> Option<Vec<u8>> {
            if input.len() != SLOT_SIZE {
                return None;
            }
            let width = read_u64_at(input, 0)? as i64;
            let height = read_u64_at(input, 8)? as i64;
            let length = read_u64_at(input, 24)?;
            let pattern = read_u64_at(input, 32)?;
            let mut writer = Writer(Vec::with_capacity(13));
            writer.word32(width.clamp(0, u32::MAX.into()) as u32);
            writer.word32(height.clamp(0, u32::MAX.into()) as u32);
            writer.byte(u8::from(pattern != 0));
            writer.word32(length as u32);
            Some(writer.0)
        })(),
        _ => None,
    };
    let Some(encoded) = encoded else {
        return false;
    };
    if encoded.len() != output.len() {
        return false;
    }
    output.copy_from_slice(&encoded);
    true
}

pub fn encode_request_ended(session: u64, input: &[u8], output: &mut [u8]) -> bool {
    if input.len() % 8 != 0 {
        return false;
    }
    let count = input.len() / 8;
    let empty_slots = output.len() == 16 + input.len();
    if !empty_slots && output.len() != 12 + input.len() {
        return false;
    }
    let mut writer = Writer(Vec::with_capacity(output.len()));
    writer.word64(session);
    writer.word32(count as u32);
    for chunk in input.chunks_exact(8) {
        let Ok(bytes) = chunk.try_into() else {
            return false;
        };
        writer.word64(u64::from_ne_bytes(bytes));
    }
    if empty_slots {
        writer.word32(0);
    }
    output.copy_from_slice(&writer.0);
    true
}

pub fn decode_reply(_: u64, input: &[u8], output: &mut [u8]) -> bool {
    if output.len() < REPLY_HEADER_SIZE {
        return false;
    }
    let Some(reply) = Reply::decode(input) else {
        return false;
    };
    let Some((type_offset, type_length)) =
        reply.type_name.map_or(Some((0, 0)), |name| slice_range(input, name.as_bytes()))
    else {
        return false;
    };
    let Some((color_space_offset, color_space_length)) =
        reply.color_space.map_or(Some((0, 0)), |bytes| slice_range(input, bytes))
    else {
        return false;
    };
    let properties_offset = 61
        + reply.type_name.map_or(0, |name| 4 + name.len())
        + reply.color_space.map_or(0, |bytes| 4 + bytes.len())
        + reply.named_color_space.map_or(0, |_| 8)
        + reply.source_bits_per_component.map_or(0, |_| 8);
    let words = [
        reply.width as u64,
        reply.height as u64,
        reply.count as u64,
        reply.orientation as u64,
        reply.pixel_width as u64,
        reply.pixel_height as u64,
        reply.row_bytes as u64,
        type_offset,
        type_length,
        color_space_offset,
        color_space_length,
        reply.named_color_space.unwrap_or(0) as u64,
        reply.source_bits_per_component.unwrap_or(0) as u64,
        properties_offset as u64,
    ];
    for (index, value) in words.into_iter().enumerate() {
        write_u64_at(output, index * 8, value);
    }
    output[112..120].copy_from_slice(&[
        u8::from(reply.opaque),
        u8::from(reply.type_name.is_some()),
        u8::from(reply.color_space.is_some()),
        u8::from(reply.named_color_space.is_some()),
        u8::from(reply.source_bits_per_component.is_some()),
        0,
        0,
        0,
    ]);
    true
}

fn write_property_from_le(reader: &mut LeReader<'_>, writer: &mut Writer, root_dictionary: bool) -> Option<()> {
    enum Step {
        Value,
        Entry,
    }
    let mut stack = vec![Step::Value];
    let mut first = true;
    while let Some(step) = stack.pop() {
        if matches!(step, Step::Entry) {
            writer.bytes(reader.bytes()?);
        }
        let tag = reader.u8()?;
        if first && root_dictionary && tag != 4 {
            return None;
        }
        first = false;
        match tag {
            0 => {
                writer.byte(0);
                writer.byte(u8::from(reader.u8()? != 0));
            }
            1 => {
                let value = reader.i64()?;
                if (value as f64) < 9_223_372_036_854_775_808.0 {
                    writer.byte(1);
                    writer.long(value);
                } else {
                    writer.byte(2);
                    writer.double(value as f64);
                }
            }
            2 => {
                writer.byte(2);
                writer.double(reader.f64()?);
            }
            3 => {
                writer.byte(3);
                writer.bytes(reader.bytes()?);
            }
            4 => {
                let count = reader.u32()? as usize;
                if count > reader.0.len() / 5 {
                    return None;
                }
                writer.byte(4);
                writer.word32(count as u32);
                stack.resize_with(stack.len() + count, || Step::Entry);
            }
            5 => {
                let count = reader.u32()? as usize;
                if count > reader.0.len() / 2 {
                    return None;
                }
                writer.byte(5);
                writer.word32(count as u32);
                stack.resize_with(stack.len() + count, || Step::Value);
            }
            _ => return None,
        }
    }
    Some(())
}

pub fn encode_reply(kind: u64, input: &[u8], output: &mut [u8]) -> bool {
    let encoded = match kind {
        1 => (|| -> Option<Vec<u8>> {
            let mut reader = LeReader(input);
            let mut writer = Writer(Vec::with_capacity(input.len()));
            write_property_from_le(&mut reader, &mut writer, false)?;
            reader.0.is_empty().then_some(writer.0)
        })(),
        0 => (|| -> Option<Vec<u8>> {
            let mut reader = LeReader(input);
            let mut writer = Writer(Vec::with_capacity(input.len()));
            for _ in 0..7 {
                writer.long(reader.i64()?);
            }
            let opaque = reader.u8()? != 0;
            let has_type = reader.u8()? != 0;
            let has_color_space = reader.u8()? != 0;
            let has_named_color_space = reader.u8()? != 0;
            let has_source_bpc = reader.u8()? != 0;
            writer.byte(u8::from(opaque));
            writer.byte(u8::from(has_type));
            if has_type {
                writer.bytes(reader.bytes()?);
            }
            writer.byte(u8::from(has_color_space));
            if has_color_space {
                writer.bytes(reader.bytes()?);
            }
            writer.byte(u8::from(has_named_color_space));
            if has_named_color_space {
                writer.long(reader.i64()?);
            }
            writer.byte(u8::from(has_source_bpc));
            if has_source_bpc {
                writer.long(reader.i64()?);
            }
            write_property_from_le(&mut reader, &mut writer, true)?;
            reader.0.is_empty().then_some(writer.0)
        })(),
        _ => None,
    };
    let Some(encoded) = encoded else {
        return false;
    };
    if encoded.len() != output.len() {
        return false;
    }
    output.copy_from_slice(&encoded);
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use telegram_image_wire::MAXIMUM_COLOR_SPACE_BYTES;

    fn wire_bytes(wire: &WireRequest) -> [u8; REQUEST_SIZE] {
        let mut buf = [0u8; REQUEST_SIZE];
        wire.write(&mut buf);
        buf
    }

    fn slot_bytes(width: i64, height: i64, length: u64, pattern: bool) -> [u8; SLOT_SIZE] {
        let mut buf = [0u8; SLOT_SIZE];
        write_u64_at(&mut buf, 0, width as u64);
        write_u64_at(&mut buf, 8, height as u64);
        write_u64_at(&mut buf, 24, length);
        write_u64_at(&mut buf, 32, u64::from(pattern));
        buf
    }

    #[test]
    fn roundtrips_request_with_named_struct_and_refuses_bad_input() {
        let wire = WireRequest {
            max_pixel_size: 1280,
            frame_index: 2,
            width: 80.0,
            height: 90.0,
            sticker_side: 512.0,
            scale: 2.0,
            background: [0.0, 0.5, 1.0, 1.0],
            foreground: [1.0, 0.0, 0.0, 1.0],
            session: 42,
            profile_offset: 0,
            profile_length: 3,
            ended_session_count: 2,
            slot_count: 1,
            slot_bytes: 8,
            background_count: 4,
            foreground_count: 4,
            format: Format::WebP as u8,
            thumbnail: 1,
            transform: 1,
            opaque: 1,
            restricts_formats: 1,
            has_size: 1,
            has_sticker_side: 1,
            has_background: 1,
            has_foreground: 1,
            has_profile: 1,
            ..WireRequest::default()
        };
        let input = wire_bytes(&wire);
        let mut prefix = vec![0u8; 37 + 16 + 8];
        assert!(encode_request(ENCODE_PREFIX, &input, &mut prefix));
        let bg_in: Vec<u8> = wire.background.into_iter().flat_map(f64::to_ne_bytes).collect();
        let fg_in: Vec<u8> = wire.foreground.into_iter().flat_map(f64::to_ne_bytes).collect();
        let mut bg_out = vec![0u8; 5 + 32];
        let mut fg_out = vec![0u8; 5 + 32];
        assert!(encode_request(ENCODE_COLOR, &bg_in, &mut bg_out));
        assert!(encode_request(ENCODE_COLOR, &fg_in, &mut fg_out));
        let mut prof_out = vec![0u8; 5];
        assert!(encode_request(ENCODE_PROFILE_HEADER, &input, &mut prof_out));

        let ended_in: Vec<u8> = [10u64, 20u64].into_iter().flat_map(u64::to_ne_bytes).collect();
        let mut ended_out = vec![0u8; 12 + ended_in.len()];
        assert!(encode_request_ended(42, &ended_in, &mut ended_out));

        let mut slot_count_out = vec![0u8; 4];
        assert!(encode_request(ENCODE_SLOT_COUNT, &input, &mut slot_count_out));
        let slot_in = slot_bytes(2, 1, 8, true);
        let mut slot_hdr = vec![0u8; 13];
        assert!(encode_request(ENCODE_SLOT, &slot_in, &mut slot_hdr));

        let mut head = Vec::new();
        head.extend_from_slice(&prefix);
        head.extend_from_slice(&bg_out);
        head.extend_from_slice(&fg_out);
        head.extend_from_slice(&prof_out);
        head.extend_from_slice(&[9, 8, 7]);
        head.extend_from_slice(&ended_out);
        head.extend_from_slice(&slot_count_out);
        head.extend_from_slice(&slot_hdr);
        head.extend_from_slice(&[1, 2, 3, 4, 5, 6, 7, 8]);

        let mut packet = [0u8; PACKET_SIZE];
        assert!(decode_request(0, &head, &mut packet));
        let decoded = WireRequest::read(&packet[..REQUEST_SIZE]).unwrap();
        assert_eq!(decoded.max_pixel_size, 1280);
        assert_eq!(decoded.frame_index, 2);
        assert_eq!(decoded.session, 42);
        assert_eq!(decoded.ended_session_count, 2);
        assert_eq!(decoded.slot_count, 1);
        assert_eq!(
            &head[decoded.profile_offset as usize..(decoded.profile_offset + decoded.profile_length) as usize],
            &[9, 8, 7]
        );
        assert_eq!(read_u64_at(&packet, ENDED_OFFSET).unwrap(), 10);
        assert_eq!(read_u64_at(&packet, ENDED_OFFSET + 8).unwrap(), 20);
        let slot_off = read_u64_at(&packet, SLOTS_OFFSET + 16).unwrap() as usize;
        let slot_len = read_u64_at(&packet, SLOTS_OFFSET + 24).unwrap() as usize;
        assert_eq!(&head[slot_off..slot_off + slot_len], &[1, 2, 3, 4, 5, 6, 7, 8]);

        assert!(!decode_request(0, &head[..head.len() - 1], &mut packet));
        let mut extended = head.clone();
        extended.push(0);
        assert!(!decode_request(0, &extended, &mut packet));
        assert!(!decode_request(0, &head, &mut [0u8; 10]));
    }

    #[test]
    fn encodes_oversized_values_without_failing_and_reader_refuses_them() {
        let mut wire = WireRequest {
            max_pixel_size: 128,
            scale: 1.0,
            format: Format::Automatic as u8,
            has_profile: 1,
            profile_length: (MAXIMUM_COLOR_SPACE_BYTES + 1) as u64,
            slot_count: 17,
            ..WireRequest::default()
        };
        let mut prefix = vec![0u8; 37];
        assert!(encode_request(ENCODE_PREFIX, &wire_bytes(&wire), &mut prefix));
        let mut prof_hdr = vec![0u8; 5];
        assert!(encode_request(ENCODE_PROFILE_HEADER, &wire_bytes(&wire), &mut prof_hdr));
        let mut tail = vec![0u8; 12];
        assert!(encode_request_ended(0, &[], &mut tail));
        let mut slot_count_out = vec![0u8; 4];
        assert!(encode_request(ENCODE_SLOT_COUNT, &wire_bytes(&wire), &mut slot_count_out));
        let mut one_slot_hdr = vec![0u8; 13];
        assert!(encode_request(ENCODE_SLOT, &slot_bytes(1, 1, 4, false), &mut one_slot_hdr));

        let mut too_many_slots = Vec::new();
        wire.has_profile = 0;
        wire.profile_length = 0;
        let mut no_prof = vec![0u8; 1];
        assert!(encode_request(ENCODE_PROFILE_HEADER, &wire_bytes(&wire), &mut no_prof));
        too_many_slots.extend_from_slice(&prefix);
        too_many_slots.extend_from_slice(&[0, 0]);
        too_many_slots.extend_from_slice(&no_prof);
        too_many_slots.extend_from_slice(&tail);
        too_many_slots.extend_from_slice(&slot_count_out);
        for _ in 0..17 {
            too_many_slots.extend_from_slice(&one_slot_hdr);
            too_many_slots.extend_from_slice(&[0, 0, 0, 255]);
        }
        let mut packet = [0u8; PACKET_SIZE];
        assert!(!decode_request(0, &too_many_slots, &mut packet));

        let mut oversized_profile = Vec::new();
        oversized_profile.extend_from_slice(&prefix);
        oversized_profile.extend_from_slice(&[0, 0]);
        oversized_profile.extend_from_slice(&prof_hdr);
        oversized_profile.resize(oversized_profile.len() + MAXIMUM_COLOR_SPACE_BYTES + 1, 1);
        let mut empty_tail = vec![0u8; 16];
        assert!(encode_request_ended(0, &[], &mut empty_tail));
        oversized_profile.extend_from_slice(&empty_tail);
        assert!(!decode_request(0, &oversized_profile, &mut packet));

        let build_reply = |color_space: Option<&[u8]>, props: &[u8]| -> Vec<u8> {
            let mut input = Vec::new();
            for value in [64i64, 64, 1, 1, 0, 0, 0] {
                input.extend_from_slice(&value.to_le_bytes());
            }
            input.extend_from_slice(&[0, 0, u8::from(color_space.is_some()), 0, 0]);
            if let Some(cs) = color_space {
                input.extend_from_slice(&(cs.len() as u32).to_le_bytes());
                input.extend_from_slice(cs);
            }
            input.extend_from_slice(props);
            let mut out = vec![0u8; input.len()];
            assert!(encode_reply(0, &input, &mut out));
            out
        };
        let mut header = [0u8; REPLY_HEADER_SIZE];

        let big_cs = vec![7u8; MAXIMUM_COLOR_SPACE_BYTES + 1];
        let empty_dict = [4u8, 0, 0, 0, 0];
        let cs_wire = build_reply(Some(&big_cs), &empty_dict);
        assert!(!decode_reply(0, &cs_wire, &mut header));

        let mut long_string = vec![4u8];
        long_string.extend_from_slice(&1u32.to_le_bytes());
        long_string.extend_from_slice(&4u32.to_le_bytes());
        long_string.extend_from_slice(b"text");
        long_string.push(3);
        long_string.extend_from_slice(&1025u32.to_le_bytes());
        long_string.resize(long_string.len() + 1025, b'x');
        let str_wire = build_reply(None, &long_string);
        assert!(!decode_reply(0, &str_wire, &mut header));

        let mut big_dict = vec![4u8];
        big_dict.extend_from_slice(&129u32.to_le_bytes());
        for i in 0..129u32 {
            let key = format!("k{i}");
            big_dict.extend_from_slice(&(key.len() as u32).to_le_bytes());
            big_dict.extend_from_slice(key.as_bytes());
            big_dict.push(1);
            big_dict.extend_from_slice(&(i as i64).to_le_bytes());
        }
        let dict_wire = build_reply(None, &big_dict);
        assert!(!decode_reply(0, &dict_wire, &mut header));
    }

    #[test]
    fn roundtrips_reply_and_property_and_refuses_bad_input() {
        let mut input = Vec::new();
        for value in [1280i64, 960, 1, 1, 1280, 960, 5120] {
            input.extend_from_slice(&value.to_le_bytes());
        }
        input.extend_from_slice(&[1, 1, 1, 1, 1]);
        input.extend_from_slice(&11u32.to_le_bytes());
        input.extend_from_slice(b"public.jpeg");
        input.extend_from_slice(&4u32.to_le_bytes());
        input.extend_from_slice(&[1, 2, 3, 4]);
        input.extend_from_slice(&1i64.to_le_bytes());
        input.extend_from_slice(&8i64.to_le_bytes());
        input.push(4);
        input.extend_from_slice(&1u32.to_le_bytes());
        input.extend_from_slice(&10u32.to_le_bytes());
        input.extend_from_slice(b"PixelWidth");
        input.push(1);
        input.extend_from_slice(&1280i64.to_le_bytes());

        let mut wire = vec![0u8; input.len()];
        assert!(encode_reply(0, &input, &mut wire));

        let mut decoded = [0u8; REPLY_HEADER_SIZE];
        assert!(decode_reply(0, &wire, &mut decoded));
        assert_eq!(read_u64_at(&decoded, 0).unwrap() as i64, 1280);
        assert_eq!(&decoded[112..117], &[1, 1, 1, 1, 1]);
        let (type_off, type_len) = (read_u64_at(&decoded, 56).unwrap() as usize, read_u64_at(&decoded, 64).unwrap() as usize);
        assert_eq!(&wire[type_off..type_off + type_len], b"public.jpeg");
        let (cs_off, cs_len) = (read_u64_at(&decoded, 72).unwrap() as usize, read_u64_at(&decoded, 80).unwrap() as usize);
        assert_eq!(&wire[cs_off..cs_off + cs_len], &[1, 2, 3, 4]);
        let props_off = read_u64_at(&decoded, 104).unwrap() as usize;
        assert_eq!(wire[props_off], 4);

        let mut prop_in = vec![1u8];
        prop_in.extend_from_slice(&7i64.to_le_bytes());
        let mut prop_out = [0u8; 9];
        assert!(encode_reply(1, &prop_in, &mut prop_out));
        assert_eq!(prop_out, [1, 0, 0, 0, 0, 0, 0, 0, 7]);

        assert!(!decode_reply(0, &wire[..wire.len() - 1], &mut decoded));
        assert!(!decode_reply(0, &wire, &mut [0u8; 16]));
    }

    #[test]
    fn validates_request_options_with_slots() {
        let make = |scale: f64, slot_count: u64, slot_bytes: u64| {
            wire_bytes(&WireRequest {
                max_pixel_size: 1024,
                scale,
                slot_count,
                slot_bytes,
                format: Format::Automatic as u8,
                ..WireRequest::default()
            })
        };
        assert!(valid_request_options(0, &make(4.0, 16, 16 * 1024 * 1024), &mut []));
        assert!(!valid_request_options(0, &make(4.5, 0, 0), &mut []));
        assert!(!valid_request_options(0, &make(1.0, 17, 0), &mut []));
        assert!(!valid_request_options(0, &make(1.0, 1, 16 * 1024 * 1024 + 1), &mut []));
    }
}
