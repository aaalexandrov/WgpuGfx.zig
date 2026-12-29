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

        pub const Body = struct {
            treeNodeIndex: u32 = 0,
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

            pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
                _ = self;
                _ = alloc;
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

            pub fn isMovable(self: *const Self) bool {
                return std.math.isFinite(self.mass);
            }

            pub fn addForce(self: *Self, f: Vec.Simd) void {
                self.acceleration += f / Vec.splat(self.getMass());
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

        pub const ForceRef = union(enum) {
            constantAcceleration: *ConstantAcceleration,
            spring: *SpringForce,

            pub const Self = @This();

            pub fn init(forcePtr: anytype) Self {
                return switch (@TypeOf(forcePtr)) {
                    *ConstantAcceleration => .{
                        .constantAcceleration = forcePtr,
                    },
                    *SpringForce => .{
                        .spring = forcePtr,
                    },
                    else => unreachable,
                };
            }

            pub fn deinit(self: Self, alloc: std.mem.Allocator) void {
                switch (self) {
                    inline else => |force| force.deinit(alloc),
                }
            }

            pub fn create(forceInit: anytype, alloc: std.mem.Allocator) !Self {
                const force = try alloc.create(@TypeOf(forceInit));
                force.* = forceInit;
                return init(force);
            }

            pub fn destroy(self: Self, alloc: std.mem.Allocator) void {
                self.deinit(alloc);
                switch (self) {
                    inline else => |force| alloc.destroy(force),
                }
            }

            pub fn apply(self: Self, body: *Body) void {
                switch (self) {
                    inline else => |force| force.apply(body),
                }
            }
        };

        pub const ConstantAcceleration = struct {
            acceleration: Vec.Simd = @splat(0),

            pub const Self = @This();

            pub fn deinit(_: *const Self, _: std.mem.Allocator) void {}

            pub fn apply(self: *const Self, body: *Body) void {
                if (body.isMovable())
                    body.acceleration += self.acceleration;
            }
        };

        pub const SpringForce = struct {
            anchor: *const Body,
            springConstant: T,
            equilibriumLength: T,
            minLength: T,
            maxLength: T,

            pub const Eps: T = 1e-4;
            pub const Self = @This();

            pub fn deinit(_: *const Self, _: std.mem.Allocator) void {}

            pub fn apply(self: *const Self, body: *Body) void {
                const deltaPos = self.anchor.transform.position - body.transform.position;
                const dist = Vec.length(deltaPos);
                if (dist < Eps)
                    return;
                const clampedDist = @min(@max(self.minLength, dist), self.maxLength);
                const f = Vec.splat(self.springConstant * (clampedDist - self.equilibriumLength) / dist) * deltaPos;
                body.addForce(f);
            }
        };

        pub const World = struct {
            tree: Tree,
            inUpdate: bool = false,
            globalForces: std.AutoArrayHashMapUnmanaged(ForceRef, void),

            pub const Tree = spatial.GeomTree(N, T, *Body, Body.toBox);
            pub const Self = @This();

            pub fn init(box: *const Box, maxLevels: u6, alloc: std.mem.Allocator) World {
                return .{
                    .tree = Tree.init(box, maxLevels, alloc),
                    .globalForces = .empty,
                };
            }

            pub fn deinit(self: *Self) void {
                const alloc = self.allocator();
                self.globalForces.deinit(alloc);
                self.tree.deinit();
            }

            pub fn addForce(self: *Self, force: ForceRef) !void {
                try self.globalForces.put(self.allocator(), force, {});
            }

            pub fn removeForce(self: *Self, force: ForceRef) void {
                self.globalForces.swapRemove(force);
            }

            pub fn addBody(self: *Self, body: *Body) !void {
                std.debug.assert(body.treeNodeIndex == 0);
                body.treeNodeIndex = try self.tree.addContent(body, null);
            }

            pub fn removeBody(self: *Self, body: *Body) void {
                std.debug.assert(body.treeNodeIndex != 0);
                self.tree.removeContent(body, body.treeNodeIndex);
                body.treeNodeIndex = 0;
            }

            pub fn updateBodyTransform(self: *Self, body: *Body) !void {
                std.debug.assert(body.treeNodeIndex != 0);
                body.treeNodeIndex = try self.tree.updateContent(body, body.treeNodeIndex);
            }

            pub fn update(self: *Self, deltaTime: f32) void {
                std.debug.assert(!self.inUpdate);
                self.inUpdate = true;
                defer self.inUpdate = false;

                const BodyUpdater = struct {
                    world: *Self,
                    deltaTime: f32,
                    fn updateBody(upd: *const @This(), body: *Body) void {
                        for (upd.world.globalForces.keys()) |force| {
                            force.apply(body);
                        }
                        body.update(upd.deltaTime);
                        upd.world.updateBodyTransform(body) catch unreachable;
                    }
                };
                const updater: BodyUpdater = .{ .world = self, .deltaTime = deltaTime };
                self.tree.forAllContent(&updater, BodyUpdater.updateBody);
            }

            pub fn allocator(self: *const Self) std.mem.Allocator {
                return self.tree.alloc;
            }
        };
    };
}
