const std = @import("std");

pub fn findWithEql(comptime T: type, haystack: []const T, needle: T) ?usize {
    for (haystack, 0..) |val, i| {
        if (std.meta.eql(val, needle))
            return i;
    }
    return null;
}
