const std = @import("std");
const vm = @import("vec_math.zig");
const geom = @import("geom.zig");
const spatial = @import("spatial.zig");

pub fn Body(comptime N: u32, comptime T: type) type {
    return struct {
        shape: GeomRef,
        transform: Transform = .{},

        center: Vec.Simd,
        mass: T,
        damping: T = 0.999,

        velocity: Vec.Simd = @splat(0),
        acceleration: Vec.Simd = @splat(0),

        pub const Vec = vm.Vec(N, T);
        pub const Transform = geom.Transform(N, T);
        pub const Box = geom.Box(N, T);
        pub const GeomRef = geom.GeomRef(N, T);
        pub const Self = @This();

        pub fn init(shape: GeomRef, density: T) Self {
            return .{
                .shape = shape,
                .center = shape.getCenter(),
                .volume = shape.getVolume() * density,
            };
        }

        pub fn getTransform(self: *const Self) Transform {
            return Transform.compose(self.transform, &.{ .position = -self.center });
        }

        pub fn setTransform(self: *Self, transform: *const Transform) void {
            self.transform = Transform.compose(transform, &.{ .position = self.center });
        }

        pub fn getMass(self: *const Self) T {
            return self.mass * self.transform.scale;
        }

        pub fn update(self: *Self, deltaTime: T) void {
            self.transform.position += self.velocity * deltaTime + self.acceleration * deltaTime * deltaTime / 2;
            self.velocity += self.acceleration * deltaTime;
            self.velocity *= std.math.pow(self.damping, deltaTime);
        }

        pub fn toBox(self: *const Self) Box {
            return switch (self.shape) {
                .box => |*b| self.transform.transformBox(b),
                .obox => |*ob| self.transform.transformOBox(ob).getBox(),
                .sphere => |*s| self.transform.transformSphere(s).getBox(),
                .convex => |*c| self.transform.transformBox(&c.getBox()),
            };
        }
    };
}

pub fn World(comptime N: u32, comptime T: type) type {
    return struct {
        tree: Tree,

        pub const Tree = spatial.GeomTree(N, T, *Body, Body.toBox);
        pub const Self = @This();
    };
}
