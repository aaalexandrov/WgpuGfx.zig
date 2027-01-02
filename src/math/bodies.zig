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

        pub const ConstraintRef = union(enum) {
            staticForce: *StaticForce,
            cable: *Cable,
            rod: *Rod,

            pub const Self = @This();

            pub fn init(constraintPtr: anytype) Self {
                return switch (@TypeOf(constraintPtr)) {
                    *StaticForce => .{.staticForce = constraintPtr,},
                    *Cable => .{.cable = constraintPtr,},
                    *Rod => .{.rod = constraintPtr,},
                    else => unreachable,
                };
            }

            pub fn deinit(self: Self, alloc: std.mem.Allocator) void {
                switch (self) {
                    inline else => |constraint| constraint.deinit(alloc),
                }
            }

            pub fn create(valInit: anytype, alloc: std.mem.Allocator) !Self {
                const val = try alloc.create(@TypeOf(valInit));
                val.* = valInit;
                return init(val);
            }

            pub fn destroy(self: Self, alloc: std.mem.Allocator) void {
                self.deinit(alloc);
                switch (self) {
                    inline else => |val| alloc.destroy(val),
                }
            }

            pub fn applyConstraint(self: Self, updater: *WorldUpdater) !void {
                switch (self) {
                    inline else => |constraint| try constraint.applyConstraint(updater),
                }
            }
        };

        pub const StaticForce = struct {
            force: ForceRef,
            targetBody: ?*Body = null,

            pub const Self = @This();

            pub fn init(initForce: anytype, targetBody: ?*Body, alloc: std.mem.Allocator) !Self {
                return .{
                    .force = try .create(initForce, alloc),
                    .targetBody = targetBody,
                };
            }

            pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
                self.force.destroy(alloc);
            }

            pub fn applyConstraint(self: *Self, updater: *WorldUpdater) !void {
                try updater.addForce(self.force, self.targetBody);
            }
        };

        pub const Cable = struct {
            bodies: [2]*Body,
            length: T,
            restitution: T,

            pub const Self = @This();

            pub fn deinit(_: *Self, _: std.mem.Allocator) void {}
            pub fn applyConstraint(self: *Self, updater: *WorldUpdater) !void {
                const posDelta = self.bodies[1].transform.position - self.bodies[0].transform.position;
                const deltaLen = Vec.length(posDelta);
                if (deltaLen < self.length)
                    return;
                try updater.addContact(&.{
                    .bodies = self.bodies,
                    .restitution = self.restitution,
                    .penetration = deltaLen - self.length,
                    .normal = Vec.normalize(posDelta),
                });
            }
        };

        pub const Rod = struct {
            bodies: [2]*Body,
            length: T,

            pub const Self = @This();
            pub fn deinit(_: *Self, _: std.mem.Allocator) void {}
            pub fn applyConstraint(self: *Self, updater: *WorldUpdater) !void {
                const posDelta = self.bodies[1].transform.position - self.bodies[0].transform.position;
                const deltaLen = Vec.length(posDelta);
                var contact: BodyContact = undefined;
                contact.bodies = self.bodies;
                contact.restitution = 0;
                if (deltaLen > self.length) {
                    contact.penetration = deltaLen - self.length;
                    contact.normal = Vec.normalize(posDelta);
                } else if (deltaLen < self.length) {
                    contact.penetration = -(deltaLen - self.length);
                    contact.normal = -Vec.normalize(posDelta);
                } else
                    return;
                try updater.addContact(&contact);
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

            pub fn calculateSeparationVelocity(self: *const Self) T {
                return Vec.dot(self.bodies[1].velocity - self.bodies[0].velocity, self.normal);
            }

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

                const deltaV = self.calculateSeparationVelocity();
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
                        self.bodies[0].velocity += Vec.splat(deltaVDiff) * self.normal;
                } else if (self.bodies[1].isMovable())
                    self.bodies[1].velocity -= Vec.splat(deltaVDiff) * self.normal
                else
                    unreachable;
            }

            pub fn resolve(self: *const Self, deltaTime: T) void {
                self.resolvePenetration();
                self.resolveVelocities(deltaTime);
            }
        };

        pub const WorldUpdater = struct {
            world: *World,
            deltaTime: T,
            globalForces: std.AutoArrayHashMapUnmanaged(ForceRef, void) = .empty,
            bodyToForces: std.AutoArrayHashMapUnmanaged(*Body, std.ArrayList(ForceRef)) = .empty,
            contacts: std.ArrayList(BodyContact) = .empty,

            pub const Self = @This();

            pub fn deinit(self: *Self) void {
                const alloc = self.allocator();
                self.globalForces.deinit(alloc);
                for (self.bodyToForces.values()) |*forces|
                    forces.deinit(alloc);
                self.bodyToForces.deinit(alloc);
                self.contacts.deinit(alloc);
            }

            pub fn clear(self: *Self) void {
                self.globalForces.clearRetainingCapacity();
                for (self.bodyToForces.values()) |*forces|
                    forces.clearRetainingCapacity();
                self.contacts.clearRetainingCapacity();
            }

            pub fn addForce(self: *Self, force: ForceRef, targetBody: ?*Body) !void {
                if (targetBody) |body| {
                    const alloc = self.allocator();
                    const bodyRes = try self.bodyToForces.getOrPutValue(alloc, body, .empty);
                    std.debug.assert(utl.findWithEql(ForceRef, bodyRes.value_ptr.items, force) == null);
                    try bodyRes.value_ptr.append(alloc, force);
                } else
                    try self.globalForces.put(self.allocator(), force, {});
            }

            pub fn addContact(self: *Self, contact: *const BodyContact) !void {
                try self.contacts.append(self.allocator(), contact.*);
            }

            fn resolveContacts(self: *Self, maxIterations: u32) void {
                for (0 .. maxIterations) |_| {
                    var fastestSeparation = std.math.inf(T);
                    var fastestSeparationContact: ?*const BodyContact = null;
                    for (self.contacts.items) |*contact| {
                        const separationVelocity = contact.calculateSeparationVelocity();
                        if (separationVelocity < fastestSeparation and (separationVelocity < 0 or contact.penetration > 0)) {
                            fastestSeparation = separationVelocity;
                            fastestSeparationContact = contact;
                        }
                    }
                    if (fastestSeparationContact) |contact|
                        contact.resolve(self.deltaTime)
                    else
                        break;
                }
            }

            fn updateBody(self: *const Self, body: *Body) void {
                for (self.globalForces.keys()) |force|
                    force.apply(body);
                if (self.bodyToForces.getEntry(body)) |forces| {
                    for (forces.value_ptr.items) |force|
                        force.apply(body);
                }
                body.update(self.deltaTime);
                self.world.updateBodyTransform(body) catch unreachable;
            }

            pub fn allocator(self: *const Self) std.mem.Allocator {
                return self.world.allocator();
            }
        };

        pub const World = struct {
            tree: Tree,
            inUpdate: bool = false,
            constraints: std.AutoArrayHashMapUnmanaged(ConstraintRef, void) = .empty,
            updater: WorldUpdater,

            pub const Tree = spatial.GeomTree(N, T, *Body, Body.toBox);
            pub const Self = @This();

            pub fn init(self: *Self, box: *const Box, maxLevels: u6, alloc: std.mem.Allocator) void {
                self.* = .{
                    .tree = Tree.init(box, maxLevels, alloc),
                    .updater = .{ .world = self, .deltaTime = 0, },
                };
            }

            pub fn deinit(self: *Self) void {
                const alloc = self.allocator();
                self.updater.deinit();
                self.constraints.deinit(alloc);
                self.tree.deinit();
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

            pub fn addConstraint(self: *Self, constraint: ConstraintRef) !void {
                try self.constraints.put(self.allocator(), constraint, {});
            }

            pub fn removeConstraint(self: *Self, constraint: ConstraintRef) void {
                _ = self.constraints.swapRemove(constraint);
            }

            pub fn update(self: *Self, deltaTime: T) !void {
                std.debug.assert(!self.inUpdate);
                self.inUpdate = true;
                defer self.inUpdate = false;

                self.updater.deltaTime = deltaTime;
                for (self.constraints.keys()) |constraint|
                    try constraint.applyConstraint(&self.updater);
                self.tree.forAllContent(&self.updater, WorldUpdater.updateBody);
                self.updater.resolveContacts(@intCast(self.updater.contacts.items.len * 4));
                self.updater.clear();
            }

            pub fn allocator(self: *const Self) std.mem.Allocator {
                return self.tree.alloc;
            }
        };
    };
}
