const std = @import("std");

/// Pure-Zig PNG encoder using stored DEFLATE blocks (zlib wrapper + CRC32 + Adler32).
/// Zero external dependencies, universally supported by browsers, GitHub, and image viewers.
pub fn encodePngRgb(allocator: std.mem.Allocator, width: u32, height: u32, rgb: []const u8) ![]u8 {
    const expected = @as(usize, width) * @as(usize, height) * 3;
    if (rgb.len != expected) return error.InvalidImageSize;

    const row_len = @as(usize, width) * 3 + 1; // +1 filter byte (0 = None)
    const raw_len = row_len * @as(usize, height);
    var raw = try allocator.alloc(u8, raw_len);
    defer allocator.free(raw);

    var y: usize = 0;
    while (y < height) : (y += 1) {
        const dst_off = y * row_len;
        const src_off = y * @as(usize, width) * 3;
        raw[dst_off] = 0; // Filter type: None
        @memcpy(raw[dst_off + 1 .. dst_off + row_len], rgb[src_off .. src_off + @as(usize, width) * 3]);
    }

    // Wrap raw scanlines in zlib stream with uncompressed DEFLATE blocks (max 65535 bytes each).
    const max_block: usize = 65535;
    const n_blocks = (raw_len + max_block - 1) / max_block;
    var zbuf: std.ArrayList(u8) = .empty;
    defer zbuf.deinit(allocator);
    try zbuf.ensureTotalCapacity(allocator, 2 + raw_len + n_blocks * 5 + 4);

    // zlib header (CMF=0x78, FLG=0x01: deflate, 32K window, no dict, fastest)
    try zbuf.append(allocator, 0x78);
    try zbuf.append(allocator, 0x01);

    var offset: usize = 0;
    while (offset < raw_len) {
        const remaining = raw_len - offset;
        const block_len = @min(remaining, max_block);
        const is_final: u8 = if (offset + block_len >= raw_len) 0x01 else 0x00;
        const len16: u16 = @intCast(block_len);
        const nlen16: u16 = ~len16;

        try zbuf.append(allocator, is_final);
        try zbuf.append(allocator, @intCast(len16 & 0xFF));
        try zbuf.append(allocator, @intCast((len16 >> 8) & 0xFF));
        try zbuf.append(allocator, @intCast(nlen16 & 0xFF));
        try zbuf.append(allocator, @intCast((nlen16 >> 8) & 0xFF));
        try zbuf.appendSlice(allocator, raw[offset .. offset + block_len]);
        offset += block_len;
    }

    const adler = adler32(raw);
    var adler_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_be, adler, .big);
    try zbuf.appendSlice(allocator, &adler_be);

    // Assemble PNG file
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const signature = [_]u8{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    try out.appendSlice(allocator, &signature);

    // IHDR
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 2; // color type: RGB
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    try appendChunk(&out, allocator, "IHDR", &ihdr);

    // IDAT
    try appendChunk(&out, allocator, "IDAT", zbuf.items);

    // IEND
    try appendChunk(&out, allocator, "IEND", &[_]u8{});

    return try out.toOwnedSlice(allocator);
}

pub fn encodePpm(allocator: std.mem.Allocator, width: u32, height: u32, rgb: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var hdr_buf: [64]u8 = undefined;
    const hdr = try std.fmt.bufPrint(&hdr_buf, "P6\n{d} {d}\n255\n", .{ width, height });
    try out.appendSlice(allocator, hdr);
    try out.appendSlice(allocator, rgb);
    return try out.toOwnedSlice(allocator);
}

fn appendChunk(out: *std.ArrayList(u8), allocator: std.mem.Allocator, chunk_type: *const [4]u8, data: []const u8) !void {
    var len_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_be, @intCast(data.len), .big);
    try out.appendSlice(allocator, &len_be);
    try out.appendSlice(allocator, chunk_type);
    try out.appendSlice(allocator, data);

    var crc_calc = std.hash.Crc32.init();
    crc_calc.update(chunk_type);
    crc_calc.update(data);
    var crc_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_be, crc_calc.final(), .big);
    try out.appendSlice(allocator, &crc_be);
}

fn adler32(data: []const u8) u32 {
    const mod_adler: u32 = 65521;
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % mod_adler;
        b = (b + a) % mod_adler;
    }
    return (b << 16) | a;
}

test "png encoder outputs valid signature and chunks" {
    const pixels = [_]u8{
        255, 0,   0,   0,   255, 0,
        0,   0,   255, 255, 255, 255,
    };
    const png = try encodePngRgb(std.testing.allocator, 2, 2, &pixels);
    defer std.testing.allocator.free(png);

    const sig = [_]u8{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    try std.testing.expectEqualSlices(u8, &sig, png[0..8]);
    try std.testing.expectEqualStrings("IHDR", png[12..16]);
    try std.testing.expectEqualStrings("IEND", png[png.len - 8 .. png.len - 4]);
}
