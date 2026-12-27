const std = @import("std");

pub fn minValue(comptime T: type) T {
    return comptime switch (@typeInfo(T)) {
        .float => -std.math.inf(T),
        .int => std.math.minInt(T),
        else => unreachable,
    };
}

pub fn maxValue(comptime T: type) T {
    return comptime switch (@typeInfo(T)) {
        .float => std.math.inf(T),
        .int => std.math.maxInt(T),
        else => unreachable,
    };
}

pub fn Interval(comptime T: type) type {
    return struct {
        limits: [2]T = .{maxValue(T), minValue(T)},

        pub const OneIfInteger = switch (@typeInfo(T)) { .int => 1, .float => 0, else => unreachable, };
        pub const Self = @This();

        pub fn size(self: *const Self) T {
            return self.limits[1] - self.limits[0] + OneIfInteger;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.limits[1] > self.limits[0];
        }

        pub fn contains(self: *const Self, v: T) bool {
            return self.limits[0] <= v and v <= self.limits[1];
        }

        pub fn clamp(self: *const Self, v: T) T {
            return @min(@max(self.limit[0], v), self.limit[1]);
        }

        pub fn getIntersection(lhs: *const Self, rhs: *const Self) Self {
            return .{ .limits = .{
                @max(lhs.limits[0], rhs.limits[0]),
                @min(lhs.limits[1], rhs.limits[1]),
            }, };
        }

        pub fn getUnion(lhs: *const Self, rhs: *const Self) Self {
            return .{ .limits {
                @min(lhs.limits[0], rhs.limits[0]),
                @max(lhs.limits[1], rhs.limits[1]),
            }, };
        }
    };
}
