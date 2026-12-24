const std = @import("std");
const vm = @import("vec_math.zig");
const geom = @import("geom.zig");
const spatial = @import("spatial.zig");

pub fn Bodies(comptime N: u32, comptime T: type) type {
    return struct {
        pub const Vec = vm.Vec(N, T);
        pub const Transform = geom.Transform(N, T);
        pub const Box = geom.Box(N, T);
        pub const GeomRef = geom.GeomRef(N, T);
        pub const Tree = spatial.GeomTree(N, T, *Body, Body.toBox);

        pub const Body = struct {
            shape: GeomRef,
            transform: Transform = .{},

            center: Vec.Simd,
            mass: T,
            damping: T = 0.999,

            velocity: Vec.Simd = @splat(0),
            acceleration: Vec.Simd = @splat(0),

            pub const Self = @This();

            pub fn init(shape: GeomRef, density: T) Self {
                return .{
                    .shape = shape,
                    .center = shape.getCenter(),
                    .mass = shape.getVolume() * density,
                };
            }

            pub fn getTransform(self: *const Self) Transform {
                return self.transform.compose(&.{ .position = -self.center });
            }

            pub fn setTransform(self: *Self, transform: *const Transform) void {
                self.transform = Transform.compose(transform, &.{ .position = self.center });
            }

            pub fn getMass(self: *const Self) T {
                return self.mass * self.transform.scale;
            }

            pub fn update(self: *Self, deltaTime: T) void {
                const deltaTimeVec: Vec.Simd = @splat(deltaTime);
                self.transform.position += self.velocity * deltaTimeVec + self.acceleration * deltaTimeVec * deltaTimeVec * @as(Vec.Simd, @splat(0.5));
                self.velocity += self.acceleration * deltaTimeVec;
                self.velocity *= @splat(std.math.pow(T, self.damping, deltaTime));
                self.acceleration = @splat(0);
            }

            pub fn toBox(self: *const Self) Box {
                return self.shape.getBoxWhenTransformed(&self.transform);
            }
        };

        pub const ForceApplication = struct {
            vtable: *const VTable,

            pub const Body_ = Body(N, T);
            pub const VTable = struct {
                deinit: *const fn (self: *Self, alloc: std.mem.Allocator) void,
                apply: *const fn (self: *const Self, body: *Body) void,
            };
            pub const Self = @This();

            pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
                self.vtable.deinit(self, alloc);
            }

            pub fn apply(self: *const Self, body: *Body) void {
                self.vtable.apply(self, body);
            }
        };

        pub const ConstantAcceleration = struct {
            application: ForceApplication = .{ .vtable = &VTable },
            acceleration: Vec.Simd,

            pub const VTable: ForceApplication.VTable = .{
                .deinit = deinit,
                .apply = apply,
            };
            pub const Self = @This();

            fn deinit(force: *ForceApplication, alloc: std.mem.Allocator) void {
                _ = force;
                _ = alloc;
            }

            fn apply(force: *const ForceApplication, body: *Body) void {
                const self: *const Self = @alignCast(@fieldParentPtr("application", force));
                body.acceleration += self.acceleration;
            }
        };

        pub const World = struct {
            tree: Tree,

            pub const Self = @This();
        };
    };
}
