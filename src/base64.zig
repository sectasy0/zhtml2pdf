const std = @import("std");

const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn encodedLen(input_len: usize) usize {
    return (input_len + 2) / 3 * 4;
}

pub fn encode(input: []const u8, output: []u8) []const u8 {
    std.debug.assert(output.len >= encodedLen(input.len));

    var source_index: usize = 0;
    var target_index: usize = 0;
    while (source_index < input.len) : (source_index += 3) {
        const a = input[source_index];
        const has_b = source_index + 1 < input.len;
        const has_c = source_index + 2 < input.len;
        const b = if (has_b) input[source_index + 1] else 0;
        const c = if (has_c) input[source_index + 2] else 0;

        output[target_index] = alphabet[a >> 2];
        output[target_index + 1] = alphabet[((a & 0x03) << 4) | (b >> 4)];
        output[target_index + 2] = if (has_b) alphabet[((b & 0x0f) << 2) | (c >> 6)] else '=';
        output[target_index + 3] = if (has_c) alphabet[c & 0x3f] else '=';
        target_index += 4;
    }

    return output[0..target_index];
}
