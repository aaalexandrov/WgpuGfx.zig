const std = @import("std");
const utl = @import("../util/util.zig");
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
            drag: *DragForce,

            pub const Self = @This();

            pub fn init(forcePtr: anytype) Self {
                return switch (@TypeOf(forcePtr)) {
                    *ConstantAcceleration => .{ .constantAcceleration = forcePtr, },
                    *SpringForce => .{ .spring = forcePtr, },
                    *DragForce => .{ .drag = forcePtr, },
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

        pub const DragForce = struct {
            k1: T = 1, // first degree coef
            k2: T = 1, // squared (second degree) coef

            pub const Self = @This();

            pub fn deinit(_: *const Self, _: std.mem.Allocator) void {}

            pub fn apply(self: *const Self, body: *Body) void {
                const dragCoef = Vec.length(body.velocity);
                const magnitude = self.k1 + self.k2 * dragCoef; // contains an implicit * dragCoef which cancels out when normalizing the velocity to get the direction
                const dragForce = -body.velocity * Vec.splat(magnitude);
                body.addForce(dragForce);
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

        pub const BodyContact = struct {
            bodies: [2]*Body,
            restitution: T,
            penetration: T,
            normal: Vec.Simd,

            pub const Self = @This();

            pub fn resolvePenetration(self: *const Self) void {
                if (self.penetration <= 0)
                    return;
                const displacement = Vec.splat(self.penetration) * self.normal;
                if (self.bodies[0].isMovable()) {
                    if (self.bodies[1].isMovable()) {
                        self.bodies[0].transform.position -= Vec.splat(self.bodies[1].mass / (self.bodies[0].mass + self.bodies[1].mass)) * displacement;
                        self.bodies[1].transform.position += Vec.splat(self.bodies[0].mass / (self.bodies[0].mass + self.bodies[1].mass)) * displacement;
                    } else
                        self.bodies[0].transform.position -= displacement;
                } else if (self.bodies[1].isMovable())
                    self.bodies[1].transform.position += displacement
                else
                    unreachable;
            }

            pub fn resolveVelocities(self: *const Self, deltaTime: T) void {
                std.debug.assert(std.math.approxEqAbs(T, Vec.length(self.normal), 1.0, 1e-5));

                const deltaV = Vec.dot(self.bodies[1].velocity - self.bodies[0].velocity, self.normal);
                if (deltaV > 0)
                    return; // bodies are separating

                var newDeltaV = -deltaV * self.restitution;

                const deltaVFromAccel = Vec.dot(self.bodies[1].acceleration - self.bodies[0].acceleration, self.normal) * deltaTime;
                if (newDeltaV < -deltaVFromAccel) // if the separation velocity is less than a single frame's worth of acceleration, make the target delta V = 0
                    newDeltaV = 0;

                const deltaVDiff = newDeltaV - deltaV;
                if (self.bodies[0].isMovable()) {
                    if (self.bodies[1].isMovable()) {
                        const deltaImp = deltaVDiff / (self.bodies[0].mass + self.bodies[1].mass);

                        const deltaV0 = deltaImp * self.bodies[1].mass;
                        self.bodies[0].velocity += Vec.splat(deltaV0) * self.normal;

                        const deltaV1 = deltaImp * self.bodies[0].mass;
                        self.bodies[1].velocity -= Vec.splat(deltaV1) * self.normal;
                    } else
                        self.bodies[0] += Vec.splat(deltaVDiff) * self.normal;
                } else if (self.bodies[1].isMovable())
                    self.bodies[1] -= Vec.splat(deltaVDiff) * self.normal
                else
                    unreachable;
            }

            pub fn resolve(self: *const Self, deltaTime: T) void {
                self.resolvePenetration();
                self.resolveVelocities(deltaTime);
            }
        };

        pub const World = struct {
            tree: Tree,
            inUpdate: bool = false,
            globalForces: std.AutoArrayHashMapUnmanaged(ForceRef, void) = .empty,
            forceToBodies: std.AutoArrayHashMapUnmanaged(ForceRef, std.ArrayList(*Body)) = .empty,
            bodyToForces: std.AutoArrayHashMapUnmanaged(*Body, std.ArrayList(ForceRef)) = .empty,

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
                for (self.forceToBodies.values()) |*bodies|
                    bodies.deinit(alloc);
                self.forceToBodies.deinit(alloc);
                for (self.bodyToForces.values()) |*forces|
                    forces.deinit(alloc);
                self.bodyToForces.deinit(alloc);
                self.tree.deinit();
            }

            pub fn addForce(self: *Self, force: ForceRef, targetBody: ?*Body) !void {
                if (targetBody) |body| {
                    const alloc = self.allocator();
                    const forceRes = try self.forceToBodies.getOrPutValue(alloc, force, .empty);
                    std.debug.assert(std.mem.findScalar(*Body, forceRes.value_ptr.items, body) == null);
                    try forceRes.value_ptr.append(alloc, body);

                    const bodyRes = try self.bodyToForces.getOrPutValue(alloc, body, .empty);
                    std.debug.assert(utl.findWithEql(ForceRef, bodyRes.value_ptr.items, force) == null);
                    try bodyRes.value_ptr.append(alloc, force);
                } else
                    try self.globalForces.put(self.allocator(), force, {});
            }

            pub fn removeForce(self: *Self, force: ForceRef, targetBody: ?*Body) void {
                if (targetBody) |body| {
                    std.debug.assert(!self.globalForces.contains(force));
                    if (self.forceToBodies.getEntry(force)) |bodies| {
                        const ind = std.mem.findScalar(*Body, bodies.value_ptr.items, body).?;
                        bodies.swapRemove(ind);
                    }

                    if (self.bodyToForces.getEntry(body)) |forces| {
                        const ind = utl.findWithEql(ForceRef, forces.value_ptr.items, force).?;
                        forces.swapRemove(ind);
                    }
                } else {
                    if (!self.globalForces.swapRemove(force)) {
                        if (self.forceToBodies.getEntry(force)) |bodies| {
                            for (bodies.value_ptr.items) |body| {
                                const forces = self.bodyToForces.getEntry(body).?;
                                const ind = utl.findWithEql(ForceRef, forces.value_ptr.items, force).?;
                                forces.swapRemove(ind);
                            }
                        }
                    }
                }
            }

            pub fn getForceTargetBodies(self: *Self, force: ForceRef) []*Bodies {
                return if (self.forceToBodies.getEntry(force)) |bodies|
                    bodies.value_ptr.items
                else
                    .{};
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
                        for (upd.world.globalForces.keys()) |force|
                            force.apply(body);
                        if (upd.world.bodyToForces.getEntry(body)) |forces| {
                            for (forces.value_ptr.items) |force|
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
