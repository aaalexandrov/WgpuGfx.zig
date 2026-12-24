const std = @import("std");
const sdl = @import("sdl3");
const wgpu = @import("wgpu");

const handles = @import("../render/handles.zig");
const wgfx = @import("../render/wgfx.zig");
const pbr = @import("pbr.zig");

const vm = @import("../math/vec_math.zig");
const geom = @import("../math/geom.zig");
const spatial = @import("../math/spatial.zig");
const bodies = @import("../math/bodies.zig").Bodies(3, f32);

const rc = @import("../util/rc_ptr.zig");

pub const Vec3 = vm.Vec(3, f32);
pub const Vec4 = vm.Vec(4, f32);
pub const Quat = vm.Quat(f32);
pub const Mat3 = vm.Mat(3, 3, f32);
pub const Mat4 = vm.Mat(4, 4, f32);
pub const Transform = geom.Transform(3, f32);
pub const Box3 = geom.Box(3, f32);
pub const Convex3 = geom.Convex(3, f32);

pub const ShaderPtr = rc.SharedPtr(wgfx.Shader, rc.DeinitCallContext);
pub const LightPtr = rc.SharedPtr(Light, Light);
pub const MaterialPtr = rc.SharedPtr(Material, Material);
pub const MeshPtr = rc.SharedPtr(Mesh, Mesh);
pub const ObjectPtr = rc.SharedPtr(Object, Object);

pub const Engine = struct {
    device: *wgfx.Device,
    scene: Scene,
    pbrShader: ShaderPtr,

    pub const Self = @This();

    pub fn init(device: *wgfx.Device, sceneBox: *const Box3, pbrShaderPath: []const u8, colorFormat: c_uint, depthStencilFormat: c_uint) !Self {
        var self: Self = undefined;
        self.device = device;
        self.scene = try Scene.init(&self, sceneBox, 10);
        self.pbrShader = .{};
        try self.pbrShader.allocate(self.allocator(), try wgfx.Shader.createRendering(
            device,
            pbrShaderPath,
            &[_]wgpu.WGPUVertexBufferLayout{
                wgfx.getVertexBufferLayout(pbr.Vertex),
            },
            &wgpu.WGPUDepthStencilState{
                .format = depthStencilFormat,
                .depthWriteEnabled = wgpu.WGPUOptionalBool_True,
                .depthCompare = wgpu.WGPUCompareFunction_Less,
                .stencilReadMask = 0xFFFFFFFF,
                .stencilWriteMask = 0xFFFFFFFF,
                .stencilFront = wgfx.defaultStencilFace,
                .stencilBack = wgfx.defaultStencilFace,
            },
            &[_]wgpu.WGPUColorTargetState{
                .{
                    .format = colorFormat,
                    .writeMask = wgpu.WGPUColorWriteMask_All,
                },
            },
        ));
        return self;
    }

    pub fn deinit(self: *Self) void {
        self.scene.deinit();
        self.pbrShader.clear(self.allocator());
    }

    pub fn allocator(self: *const Self) std.mem.Allocator {
        return self.device.alloc;
    }
};

pub const ParamsBuffer = struct {
    content: []align(16) u8,
    buffer: wgfx.Buffer,
    dirty: bool,

    pub const Self = @This();

    pub fn init(engine: *const Engine, name: []const u8, comptime T: type, content: *const T) !Self {
        const contentSlice: []align(16) u8 = @ptrCast(try engine.allocator().dupe(T, content[0..1]));
        return .{
            .content = contentSlice,
            .buffer = wgfx.Buffer.create(engine.device, name, wgpu.WGPUBufferUsage_Uniform, contentSlice),
            .dirty = true,
        };
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        alloc.free(self.content);
        self.buffer.deinit();
    }

    pub fn get(self: *const Self, comptime T: type) *const T {
        std.debug.assert(@sizeOf(T) == self.content.len);
        return @ptrCast(self.content.ptr);
    }

    pub fn set(self: *Self, comptime T: type, content: *const T) void {
        std.debug.assert(@sizeOf(T) == self.content.len);
        @memcpy(self.content, std.mem.asBytes(content));
        self.dirty = true;
    }

    pub fn update(self: *Self) void {
        if (self.dirty) {
            self.buffer.write(0, self.content);
            self.dirty = false;
        }
    }
};

pub const Camera = struct {
    transform: Transform = .{},
    proj: Mat4.Simd,
    params: ParamsBuffer,
    frustum: Convex3,

    const Self = @This();
    const PostProjBox: Box3 = .{ .min = Vec3.load(.{ -1, -1, 0 }), .max = Vec3.load(.{ 1, 1, 1 }) };

    pub fn init(engine: *const Engine, name: []const u8, transform: *const Transform, proj: *const Mat4.Simd) !Self {
        var self: Self = .{
            .transform = transform.*,
            .proj = proj.*,
            .params = try ParamsBuffer.init(engine, name, pbr.Camera, &std.mem.zeroes(pbr.Camera)),
            .frustum = try Convex3.initFromBox(&PostProjBox, engine.allocator()),
        };
        try self.updateParams();
        return self;
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        self.params.deinit(alloc);
        self.frustum.deinit(alloc);
    }

    pub fn getView(self: *const Self) Mat4.Simd {
        return self.transform.inverse().toMatrix();
    }

    pub fn getProj(self: *const Self) Mat4.Simd {
        return self.proj;
    }

    pub fn setTransform(self: *Self, transform: *const Transform) !void {
        self.transform = transform.*;
        try self.updateParams();
    }

    pub fn setProj(self: *Self, proj: *const Mat4.Simd) !void {
        self.proj = proj.*;
        try self.updateParams();
    }

    fn pollTransformChange(timeDelta: f32) Transform {
        const keys = sdl.SDL_GetKeyboardState(null);

        var deltaPos = Vec3.splat(0);
        if (keys[sdl.SDL_SCANCODE_A])
            deltaPos[0] -= 1;
        if (keys[sdl.SDL_SCANCODE_D])
            deltaPos[0] += 1;
        if (keys[sdl.SDL_SCANCODE_F])
            deltaPos[1] -= 1;
        if (keys[sdl.SDL_SCANCODE_R])
            deltaPos[1] += 1;
        if (keys[sdl.SDL_SCANCODE_W])
            deltaPos[2] -= 1;
        if (keys[sdl.SDL_SCANCODE_S])
            deltaPos[2] += 1;
        var speed: f32 = 5.0;
        if (keys[sdl.SDL_SCANCODE_LSHIFT])
            speed *= 4;
        if (keys[sdl.SDL_SCANCODE_LCTRL])
            speed /= 4;
        deltaPos *= @splat(timeDelta * speed);

        var deltaAngle = Vec3.splat(0);
        if (keys[sdl.SDL_SCANCODE_T])
            deltaAngle[0] -= 1;
        if (keys[sdl.SDL_SCANCODE_G])
            deltaAngle[0] += 1;
        if (keys[sdl.SDL_SCANCODE_E])
            deltaAngle[1] -= 1;
        if (keys[sdl.SDL_SCANCODE_Q])
            deltaAngle[1] += 1;
        if (keys[sdl.SDL_SCANCODE_Z])
            deltaAngle[2] -= 1;
        if (keys[sdl.SDL_SCANCODE_C])
            deltaAngle[2] += 1;
        deltaAngle *= @splat(timeDelta * std.math.degreesToRadians(120));

        var deltaRot = Quat.identity();
        inline for (0..3) |d|
            deltaRot = Quat.mul(deltaRot, Quat.axisAngle(Vec3.cardinal(@intCast(d), 1.0), deltaAngle[d]));

        return .{ .position = deltaPos, .rotation = .{ .quat = deltaRot } };
    }

    pub fn update(self: *Self, deltaTime: f32) void {
        const delta = pollTransformChange(deltaTime);
        self.setTransform(&self.transform.compose(&delta)) catch unreachable;
    }

    fn updateParams(self: *Self) !void {
        const viewProj = Mat4.mul(4, self.getProj(), self.getView());
        const camParams: pbr.Camera = .{
            .viewProjectionMatrix = Mat4.store(viewProj),
            .viewPos = self.transform.position,
        };
        self.params.set(pbr.Camera, &camParams);

        const invViewProj = try Mat4.inverse(viewProj);
        for (0..8) |c| {
            const selector = Box3.cornerSelector(@intCast(c));
            const postProjCorner = @select(f32, selector, PostProjBox.max, PostProjBox.min);
            const homogenousCorner = Mat4.mulMatVec(invViewProj, Vec3.toDim(4, postProjCorner, 1));
            self.frustum.vertices[c] = Vec4.toAffine(homogenousCorner);
        }
    }
};

pub const Light = struct {
    params: ParamsBuffer,

    const Self = @This();

    pub fn init(engine: *const Engine, name: []const u8, lightParams: *const pbr.Light) !Light {
        return .{
            .params = try ParamsBuffer.init(engine, name, pbr.Light, lightParams),
        };
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        self.params.deinit(alloc);
    }

    pub fn update(self: *Self, deltaTime: f32) void {
        _ = self;
        _ = deltaTime;
    }
};

pub const Material = struct {
    shader: ShaderPtr,
    params: ParamsBuffer,

    const Self = @This();

    pub fn init(engine: *const Engine, name: []const u8, materialParams: *const pbr.Material) !Self {
        return .{
            .shader = engine.pbrShader.copy(),
            .params = try ParamsBuffer.init(engine, name, pbr.Material, materialParams),
        };
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        self.shader.clear(alloc);
        self.params.deinit(alloc);
    }
};

pub const Mesh = struct {
    vertices: wgfx.Buffer,
    indices: wgfx.Buffer,
    numIndices: u32,
    bound: geom.Geom(3, f32),

    const Self = @This();

    pub fn init(engine: *const Engine, name: []const u8, vertices: []const pbr.Vertex, indices: []const u32) Mesh {
        var box: Box3 = .{};
        for (vertices) |v|
            box = box.addPoint(Vec3.load(v.position));
        return .{
            .vertices = wgfx.Buffer.create(engine.device, name, wgpu.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(vertices)),
            .indices = wgfx.Buffer.create(engine.device, name, wgpu.WGPUBufferUsage_Index, std.mem.sliceAsBytes(indices)),
            .numIndices = @intCast(indices.len),
            .bound = .{ .box = box },
        };
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        self.vertices.deinit();
        self.indices.deinit();
        self.bound.deinit(alloc);
    }
};

pub const Object = struct {
    material: MaterialPtr = .{},
    mesh: MeshPtr = .{},
    transform: Transform = .{},
    scene: ?*Scene = null,
    body: ?*bodies.Body = null,
    params: ParamsBuffer,
    bindGroup: handles.BindGroup,

    const Self = @This();

    pub fn init(engine: *const Engine, name: []const u8, material: MaterialPtr, mesh: MeshPtr, trans: *const Transform) !Object {
        var self: Self = .{
            .material = material.copy(),
            .mesh = mesh.copy(),
            .params = try ParamsBuffer.init(engine, name, pbr.Transform, &std.mem.zeroes(pbr.Transform)),
            .bindGroup = undefined,
        };
        self.bindGroup = material.data().?.shader.data().?.createBindGroup(name, 0, .{
            self.params.buffer.buffer,
            self.material.data().?.params.buffer.buffer,
            engine.scene.light.params.buffer.buffer,
            engine.scene.camera.params.buffer.buffer,
        }).?;
        try self.setTransform(trans);
        return self;
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        if (self.body) |body|
            alloc.destroy(body);
        wgpu.wgpuBindGroupRelease(self.bindGroup);
        self.material.clear(alloc);
        self.mesh.clear(alloc);
        self.params.deinit(alloc);
    }

    pub fn setScene(self: *Self, scene: ?*Scene, alloc: std.mem.Allocator) !void {
        var selfPtr: ObjectPtr = .{};
        defer selfPtr.clear(alloc);
        selfPtr.assignPtr(self, alloc);

        if (self.scene) |curScene|
            curScene.removeObject(selfPtr);

        if (scene) |newScene|
            try newScene.addObject(selfPtr);

        self.scene = scene;
    }

    pub fn setBody(self: *Self, density: f32, alloc: std.mem.Allocator) !void {
        std.debug.assert(self.body == null);
        self.body = try alloc.create(bodies.Body);
        self.body.?.* = bodies.Body.init(self.mesh.data().?.bound.ref(), density);
    }

    pub fn setTransform(self: *Self, trans: *const Transform) !void {
        var selfPtr: ObjectPtr = .{};

        if (self.scene) |scene| {
            selfPtr.assignPtr(self, scene.allocator());
            scene.removeObject(selfPtr);
        }

        self.transform = trans.*;
        const transformMat = self.transform.toMatrix();
        const transParams: pbr.Transform = .{
            .modelMatrix = Mat4.store(transformMat),
        };
        self.params.set(pbr.Transform, &transParams);

        if (self.scene) |scene| {
            try scene.addObject(selfPtr);
            selfPtr.clear(scene.allocator());
        }
    }

    pub fn update(self: *Self, deltaTime: f32) void {
        if (self.body) |body| {
            const scene = self.scene.?;
            scene.gravity.application.apply(body);
            body.update(deltaTime);
            self.setTransform(&body.getTransform()) catch unreachable;

            if (self.transform.position[2] < 0) {
                self.scene.?.allocator().destroy(body);
                self.body = null;
            }
        }
    }

    pub fn updateRendering(self: *Self) !void {
        self.material.data().?.params.update();
        self.params.update();
    }

    fn objectPtrToBox(objPtr: ObjectPtr) Box3 {
        const self = objPtr.data().?;
        return self.mesh.data().?.bound.ref().getBoxWhenTransformed(&self.transform);
    }
};

pub const Scene = struct {
    tree: SpatialTree,
    light: Light,
    camera: Camera,
    gravity: bodies.ConstantAcceleration,

    const Self = @This();
    const SpatialTree = spatial.GeomTree(3, f32, ObjectPtr, Object.objectPtrToBox);

    pub fn init(engine: *const Engine, box: *const Box3, maxLevels: u6) !Scene {
        return .{
            .tree = SpatialTree.init(box, maxLevels, engine.allocator()),
            .light = try Light.init(engine, "sun", &.{
                .lightDirection = Vec3.normalize(Vec3.load(.{ 1.0, 2.0, 3.0 })),
                .lightColor = .{ 0.8, 0.8, 0.8 },
                .ambientColor = .{ 0.15, 0.15, 0.15 },
            }),
            .camera = try Camera.init(engine, "Camera", &.{}, &Mat4.diag(1)),
            .gravity = .{.acceleration = Vec3.load(.{0, 0, -10})},
        };
    }

    fn clearObjPtr(self: *Self, obj: ObjectPtr) void {
        var o = obj;
        o.clear(self.allocator());
    }

    pub fn deinit(self: *Self) void {
        const alloc = self.allocator();
        self.light.deinit(alloc);
        self.camera.deinit(alloc);
        self.tree.forAllContent(self, clearObjPtr);
        self.tree.deinit();
    }

    fn addObject(self: *Self, obj: ObjectPtr) !void {
        try self.tree.addContent(obj.copy());
    }

    fn removeObject(self: *Self, obj: ObjectPtr) void {
        self.tree.removeContent(obj);
        var objPtr = obj;
        objPtr.clear(self.allocator());
    }

    pub fn update(self: *Self, deltaTime: f32) void {
        self.camera.update(deltaTime);
        self.light.update(deltaTime);

        const Updater = struct {
            alloc: std.mem.Allocator,
            objs: std.ArrayList(ObjectPtr) = .empty,
            fn deinit(upd: *@This()) void {
                upd.objs.deinit(upd.alloc);
            }
            fn updateObj(upd: *@This(), obj: ObjectPtr) void {
                upd.objs.append(upd.alloc, obj) catch unreachable;
            }
        };
        var updater: Updater = .{ .alloc = self.allocator(), };
        defer updater.deinit();
        self.tree.forAllContent(&updater, Updater.updateObj);
        for (updater.objs.items) |obj| {
            obj.data().?.update(deltaTime);
        }
    }

    pub fn render(self: *Self, renderPass: handles.RenderPassEncoder) void {
        const RenderCtx = struct {
            scene: *Scene,
            renderPass: handles.RenderPassEncoder,

            fn renderObj(ctx: *const @This(), objPtr: ObjectPtr) void {
                const obj = objPtr.data().?;
                const dist = switch (obj.mesh.data().?.bound) {
                    inline else => |*geo| geom.GJK(3, f32).distance(Convex3, &ctx.scene.camera.frustum, @TypeOf(geo.*), geo, &obj.transform),
                };
                if (dist > 1e-4)
                    return;

                obj.updateRendering() catch @panic("Error updating object!");

                const material = obj.material.data().?;
                ctx.renderPass.wgpuRenderPassEncoderSetPipeline(material.shader.data().?.pipeline.render);
                const mesh = obj.mesh.data().?;
                ctx.renderPass.wgpuRenderPassEncoderSetVertexBuffer(0, mesh.vertices.buffer, 0, mesh.vertices.buffer.wgpuBufferGetSize());
                ctx.renderPass.wgpuRenderPassEncoderSetIndexBuffer(mesh.indices.buffer, wgpu.WGPUIndexFormat_Uint32, 0, mesh.indices.buffer.wgpuBufferGetSize());
                ctx.renderPass.wgpuRenderPassEncoderSetBindGroup(0, obj.bindGroup, 0, null);
                ctx.renderPass.wgpuRenderPassEncoderDrawIndexed(mesh.numIndices, 1, 0, 0, 0);
            }
        };
        const renderCtx: RenderCtx = .{ .scene = self, .renderPass = renderPass };

        self.camera.params.update();
        self.light.params.update();

        const frustumBox = self.camera.frustum.getBox();
        self.tree.forIntersectingContentBoxes(&frustumBox, &renderCtx, RenderCtx.renderObj);
    }

    pub fn allocator(self: *const Self) std.mem.Allocator {
        return self.tree.alloc;
    }
};
