const std = @import("std");
const sdl = @import("sdl3");
const wgpu = @import("wgpu");
const zstbi = @import("zstbi");

const wgfx = @import("render/wgfx.zig");
const handles = wgfx.handles;
const font = @import("render/font_render.zig");
const vm = @import("math/vec_math.zig");
const eng = @import("engine/engine.zig");
const pbr = @import("engine/pbr.zig");

const Mat4 = vm.Mat(4, 4, f32);
const Mat3 = vm.Mat(3, 3, f32);
const Vec3 = vm.Vec(3, f32);
const Transform = eng.Transform;

const sceneFovY = std.math.degreesToRadians(60);
const sceneNear: f32 = 0.1;
const sceneFar: f32 = 500.0;


const PlainUniforms = extern struct {
    worldViewProj: [4][4]f32 = @bitCast(Mat4.diag(1.0)),
};

const PlainVertexPosColorUv = extern struct {
    pos: [3]f32,
    color: [3]f32,
    uv: [2]f32,
};

const PlainVertices = [_]PlainVertexPosColorUv{
    .{ .pos = .{ -0.5, -0.5, 0.0 }, .color = .{ 1, 0, 0 }, .uv = .{ 0, 0 } },
    .{ .pos = .{ 0.5, -0.5, 0.0 }, .color = .{ 0, 1, 0 }, .uv = .{ 0, 1 } },
    .{ .pos = .{ 0.0, 0.5, 0.0 }, .color = .{ 0, 0, 1 }, .uv = .{ 1, 1 } },
};

const CubeMesh = struct {
    vertices: [24]pbr.Vertex,
    indices: [36]u32,
};

/// An axis aligned cube centred on the origin, `size` is the edge length.
/// Faces are wound counter clockwise and their normals point outwards.
fn makeCube(size: f32) CubeMesh {
    const h = size * 0.5;
    // One entry per face: the outward normal plus a hint used to build an
    // orthonormal in-plane basis (u, v) with cross(u, v) == normal.
    const Face = struct { normal: [3]f32, upHint: [3]f32 };
    const faces = [_]Face{
        .{ .normal = .{ 1, 0, 0 }, .upHint = .{ 0, 1, 0 } },
        .{ .normal = .{ -1, 0, 0 }, .upHint = .{ 0, 1, 0 } },
        .{ .normal = .{ 0, 1, 0 }, .upHint = .{ 0, 0, -1 } },
        .{ .normal = .{ 0, -1, 0 }, .upHint = .{ 0, 0, 1 } },
        .{ .normal = .{ 0, 0, 1 }, .upHint = .{ 0, 1, 0 } },
        .{ .normal = .{ 0, 0, -1 }, .upHint = .{ 0, 1, 0 } },
    };

    var res: CubeMesh = undefined;
    for (faces, 0..) |face, i| {
        const n = Vec3.normalize(Vec3.load(face.normal));
        const u = Vec3.normalize(Vec3.cross(Vec3.load(face.upHint), n));
        const v = Vec3.cross(n, u);
        const origin = n * @as(Vec3.Simd, @splat(h));
        const du = u * @as(Vec3.Simd, @splat(h));
        const dv = v * @as(Vec3.Simd, @splat(h));

        const corners = [4]Vec3.Simd{ origin - du - dv, origin + du - dv, origin + du + dv, origin - du + dv };
        inline for (corners, 0..) |corner, c| {
            const vi = i * 4 + c;
            res.vertices[vi] = .{
                .position = Vec3.store(corner),
                .normal = face.normal,
            };
            if (c < 2) {
                const base: u32 = @intCast(i * 6 + c * 3);
                // Split the quad along the v0-v2 diagonal into (0,1,2) and (0,2,3).
                // The first triangle starts at corner c; the second always starts at
                // corner 0. Starting it at corner 1 instead would make the two
                // triangles share a side of the square: they would overlap in the
                // wedge near that side and leave a triangular hole (apex at the face
                // centre) near the opposite side.
                const first: u32 = @intCast(if (c == 0) vi else i * 4);
                res.indices[base + 0] = @intCast(first);
                res.indices[base + 1] = @intCast(i * 4 + (c + 1) % 4);
                res.indices[base + 2] = @intCast(i * 4 + (c + 2) % 4);
            }
        }
    }
    return res;
}

/// Right handed look at: a camera standing at `eye` and aiming at `target`.
/// The camera looks along -Z of its own space, which matches Mat4.perspective;
/// the resulting rotation matrix has the camera axes (right, up, back) as columns.
fn lookAt(eye: Vec3.Simd, target: Vec3.Simd, worldUp: Vec3.Simd) Transform {
    const back = Vec3.normalize(eye - target);
    const right = Vec3.normalize(Vec3.cross(worldUp, back));
    const up = Vec3.cross(back, right);
    const camRotation: Mat3.Simd = .{ right, up, back };
    return .{
        .position = eye,
        .rotation = Transform.Rot.fromMatrix(camRotation),
    };
}

/// Fills `engine.scene` with a cube at the origin and puts the camera at `eye`,
/// looking at `target`. Returns a handle to the cube object; the scene keeps its
/// own reference.
/// TODO: Scene.render() is still a stub, so nothing draws this scene yet.
fn initSimpleScene(
    engine: *eng.Engine,
    eye: Vec3.Simd,
    target: Vec3.Simd,
    worldUp: Vec3.Simd,
    aspect: f32,
) !eng.ObjectPtr {
    const alloc = engine.allocator();

    var meshPtr: eng.MeshPtr = .{};
    defer meshPtr.clear(alloc); // the scene copies the handle, this one only lives until addObject
    const cube = makeCube(1.0);
    try meshPtr.allocate(alloc, eng.Mesh.init(engine, "Cube", &cube.vertices, &cube.indices));

    var materialPtr: eng.MaterialPtr = .{};
    defer materialPtr.clear(alloc);
    try materialPtr.allocate(alloc, try eng.Material.init(engine, "CubeMaterial", &.{
        .albedo = .{ 0.85, 0.45, 0.2 },
        .roughness = 0.35,
        .metallic = 0.0,
        .ao = 1.0,
    }));

    var cubeObject: eng.ObjectPtr = .{};
    defer cubeObject.clear(alloc);
    try cubeObject.allocate(alloc, try eng.Object.init(engine, "Cube", materialPtr, meshPtr, &.{}));
    try engine.scene.addObject(cubeObject);

    try engine.scene.camera.setTransform(&lookAt(eye, target, worldUp));
    try engine.scene.camera.setProj(&Mat4.perspective(sceneFovY, aspect, sceneNear, sceneFar));

    return cubeObject.copy();
}

const Vec4 = vm.Vec(4, f32);

/// Applies a mat4 to a point (w = 1) and performs the perspective divide.
fn projectToNdc(m: Mat4.Simd, p: Vec3.Simd) Vec3.Simd {
    const clip = Mat4.mulMatVec(m, Vec4.Simd{ p[0], p[1], p[2], 1 });
    return Vec3.load(.{ clip[0], clip[1], clip[2] }) * @as(Vec3.Simd, @splat(1 / clip[3]));
}

test "makeCube has outward normals and counter clockwise winding" {
    const cube = makeCube(2.0);
    for (cube.vertices) |v| {
        const pos = Vec3.load(v.position);
        try std.testing.expectApproxEqAbs(@as(f32, 1), Vec3.length(Vec3.load(v.normal)), 1e-5);
        // every vertex sits on the surface of the cube
        try std.testing.expectApproxEqAbs(@as(f32, 1), @max(@abs(Vec3.get(pos, 0)), @max(@abs(Vec3.get(pos, 1)), @abs(Vec3.get(pos, 2)))), 1e-5);
    }
    var tri: usize = 0;
    while (tri < cube.indices.len) : (tri += 3) {
        const a = Vec3.load(cube.vertices[cube.indices[tri]].position);
        const b = Vec3.load(cube.vertices[cube.indices[tri + 1]].position);
        const c = Vec3.load(cube.vertices[cube.indices[tri + 2]].position);
        const n = Vec3.load(cube.vertices[cube.indices[tri]].normal);
        // cross(b - a, c - a) must point along the outward normal
        try std.testing.expect(Vec3.dot(Vec3.cross(b - a, c - a), n) > 0.5);
    }
    // Each quad must be split along a diagonal: its two triangles share exactly
    // one edge, and that edge must join opposite corners (distance 2 around the
    // quad), not neighbouring ones. Sharing a side would overlap the triangles
    // near that side and leave a triangular hole with its apex in the middle of
    // the face, which the winding check above cannot detect.
    for (0..6) |f| {
        var shared: [2]usize = undefined;
        var count: usize = 0;
        for (cube.indices[f * 6 .. f * 6 + 3]) |a| {
            for (cube.indices[f * 6 + 3 .. f * 6 + 6]) |b| {
                if (a == b) {
                    shared[count] = a % 4;
                    count += 1;
                }
            }
        }
        try std.testing.expect(count == 2);
        const d = if (shared[0] > shared[1]) shared[0] - shared[1] else shared[1] - shared[0];
        try std.testing.expect(@min(d, 4 - d) == 2);
    }
}

test "lookAt centres the target in view" {
    const eye = Vec3.load(.{ 2.5, 1.8, 3.0 });
    const cam = lookAt(eye, Vec3.splat(0), Vec3.cardinal(1, 1));

    // the camera basis is orthonormal and right handed
    const r = cam.rotation.toMatrix();
    try std.testing.expectApproxEqAbs(@as(f32, 1), Vec3.length(r[0]), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), Vec3.dot(r[0], r[1]), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), Vec3.dot(Vec3.cross(r[0], r[1]), r[2]), 1e-5);

    const viewProj = Mat4.mul(4, Mat4.perspective(sceneFovY, 1.6, sceneNear, sceneFar), cam.inverse().toMatrix());

    // the cube at the origin lands dead centre, inside the depth range
    const ndc = projectToNdc(viewProj, Vec3.splat(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0), Vec3.get(ndc, 0), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), Vec3.get(ndc, 1), 1e-4);
    try std.testing.expect(Vec3.get(ndc, 2) > 0.0 and Vec3.get(ndc, 2) < 1.0);

    // depth grows away from the camera, and the range is [0, 1] (Vulkan/WebGPU style)
    const forward = -Vec3.normalize(eye); // unit view direction: from the eye towards the origin
    const closer = projectToNdc(viewProj, eye + forward * @as(Vec3.Simd, @splat(1.0)));
    const further = projectToNdc(viewProj, eye + forward * @as(Vec3.Simd, @splat(6.0)));
    try std.testing.expect(Vec3.get(closer, 2) > 0.0 and Vec3.get(closer, 2) < Vec3.get(ndc, 2));
    try std.testing.expect(Vec3.get(further, 2) > Vec3.get(ndc, 2) and Vec3.get(further, 2) < 1.0);

    // a point behind the camera has a negative clip w and gets clipped away
    const behindPos = eye - forward * @as(Vec3.Simd, @splat(1.0));
    const behind = Mat4.mulMatVec(viewProj, Vec4.Simd{ behindPos[0], behindPos[1], behindPos[2], 1 });
    try std.testing.expect(behind[3] < 0.0);
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const io = init.io;

    try zstbi.init(alloc);
    defer zstbi.deinit();

    var device = wgfx.Device.create(alloc, io);
    defer device.deinit();

    try sdl_errify(sdl.SDL_Init(sdl.SDL_INIT_VIDEO));
    defer sdl.SDL_Quit();

    const windowName = "Wgpu Gfx";
    const window = sdl.SDL_CreateWindow(windowName, 600, 600, sdl.SDL_WINDOW_RESIZABLE).?;
    defer sdl.SDL_DestroyWindow(window);

    var surface = wgfx.Surface.create(&device, window, windowName);
    defer surface.deinit();

    device.init(&surface);

    const depthStencilFormat = wgpu.WGPUTextureFormat_Depth32Float;

    var plainShader = try wgfx.Shader.createRendering(
        &device,
        "data/plain.wgsl",
        &[_]wgpu.WGPUVertexBufferLayout{
            wgfx.getVertexBufferLayout(PlainVertexPosColorUv),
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
                .format = surface.format,
                .writeMask = wgpu.WGPUColorWriteMask_All,
            },
        },
    );
    defer plainShader.deinit();

    var fontShader = try wgfx.Shader.createRendering(
        &device,
        "data/plain.wgsl",
        &[_]wgpu.WGPUVertexBufferLayout{
            wgfx.getVertexBufferLayout(PlainVertexPosColorUv),
        },
        &wgpu.WGPUDepthStencilState{
            .format = depthStencilFormat,
            .depthWriteEnabled = wgpu.WGPUOptionalBool_False,
            .depthCompare = wgpu.WGPUCompareFunction_Always,
            .stencilReadMask = 0xFFFFFFFF,
            .stencilWriteMask = 0xFFFFFFFF,
            .stencilFront = wgfx.defaultStencilFace,
            .stencilBack = wgfx.defaultStencilFace,
        },
        &[_]wgpu.WGPUColorTargetState{
            .{
                .format = surface.format,
                .blend = &wgfx.BlendStates.alpha_blending,
                .writeMask = wgpu.WGPUColorWriteMask_All,
            },
        },
    );
    defer fontShader.deinit();

    var engine: eng.Engine = try eng.Engine.init(&device, &eng.Box3{.min = eng.Vec3.splat(-100.0), .max = eng.Vec3.splat(100)}, "data/pbr.wgsl", surface.format, depthStencilFormat);
    defer engine.deinit();

    const startWidth, const startHeight = try getWindowSize(window);
    var cubeObject = try initSimpleScene(
        &engine,
        Vec3.load(.{ 2.5, 1.8, 3.0 }), // eye
        Vec3.splat(0), // target: the cube at the origin
        Vec3.cardinal(1, 1), // world up
        @as(f32, @floatFromInt(startWidth)) / @as(f32, @floatFromInt(startHeight)),
    );
    defer cubeObject.clear(engine.allocator());

    var plainVerticesBuffer = wgfx.Buffer.create(&device, "PlainVertices", wgpu.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(&PlainVertices));
    defer plainVerticesBuffer.deinit();

    var plainUniforms = PlainUniforms{};
    var plainUniformsBuffer = wgfx.Buffer.createFromPtr(&device, "PlainUniforms", wgpu.WGPUBufferUsage_Uniform, &plainUniforms);
    defer plainUniformsBuffer.deinit();

    var linearRepeatSampler = wgfx.Sampler.create(&device, &wgpu.WGPUSamplerDescriptor{
        .label = handles.stringView("LinearRepeat"),
        .addressModeU = wgpu.WGPUAddressMode_Repeat,
        .addressModeV = wgpu.WGPUAddressMode_Repeat,
        .addressModeW = wgpu.WGPUAddressMode_Repeat,
        .minFilter = wgpu.WGPUFilterMode_Linear,
        .magFilter = wgpu.WGPUFilterMode_Linear,
        .mipmapFilter = wgpu.WGPUMipmapFilterMode_Linear,
        .lodMaxClamp = 32,
        .maxAnisotropy = 1,
    });
    defer linearRepeatSampler.deinit();
    var texData: [512][512][4]u8 = undefined;
    for (&texData, 0..) |*row, y| {
        for (row, 0..) |*pixel, x| {
            const v: u8 = @truncate(255 * ((x / 16 + y / 16) % 2));
            pixel.* = @splat(v);
        }
    }
    var plainTexture = wgfx.Texture.createFromDesc(&device, &wgpu.WGPUTextureDescriptor{
        .label = handles.stringView("Texture"),
        .usage = wgpu.WGPUTextureUsage_TextureBinding | wgpu.WGPUTextureUsage_CopyDst | wgpu.WGPUTextureUsage_StorageBinding,
        .format = wgpu.WGPUTextureFormat_RGBA8Unorm,
        .mipLevelCount = wgfx.Texture.getMaxNumLevels(@intCast(texData[0].len), @intCast(texData.len), 1),
        .size = .{
            .width = @intCast(texData[0].len),
            .height = @intCast(texData.len),
        },
    });
    defer plainTexture.deinit();
    plainTexture.writeLevel(0, 0, std.mem.sliceAsBytes(&texData));
    device.downsample.downsample(&plainTexture, null);

    var fontRender = try font.FontRender.init(&device, "data/font_rgba_10x20.png", &fontShader, &linearRepeatSampler);
    defer fontRender.deinit();

    const plainBindGroup = plainShader.createBindGroup("Plain", 0, .{ plainUniformsBuffer.buffer, linearRepeatSampler.sampler, plainTexture.view }).?;
    defer wgpu.wgpuBindGroupRelease(plainBindGroup);

    var commands = wgfx.Commands.create(&device, "commands");
    defer commands.deinit();

    var depthTexture: ?wgfx.Texture = null;
    defer wgfx.deinitObj(&depthTexture);

    var frames: i64 = 0;
    const timeStart = std.Io.Timestamp.now(io, .awake);
    var timePrev = timeStart;
    var running = true;
    var event = std.mem.zeroes(sdl.SDL_Event);
    while (running) {
        while (sdl.SDL_PollEvent(&event)) {
            switch (event.type) {
                sdl.SDL_EVENT_QUIT => running = false,
                else => {},
            }
        }
        const width, const height = try getWindowSize(window);
        var needReconfigure = if (surface.config) |*surfConfig|
            surfConfig.width != width or surfConfig.height != height
        else
            false;
        if (!needReconfigure) {
            const surfTexViewOrError = surface.acquireTexture();
            if (surfTexViewOrError) |surfTexView| {
                {
                    const timeNow = std.Io.Timestamp.now(io, .awake);
                    const angle = @as(f64, @floatFromInt(timeStart.durationTo(timeNow).toNanoseconds())) / 1e9;
                    const rot = Mat4.rotate3D(4, @floatCast(angle), .{ 0, 0, -1, 0 });
                    const wtoh = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height));
                    const ortho = Mat4.orthographic(-1 * wtoh, 1 * wtoh, -1, 1, 0, 1);
                    plainUniforms.worldViewProj = @bitCast(Mat4.mul(4, ortho, rot));
                    plainUniformsBuffer.writePtr(0, &plainUniforms);

                    var msgBuf: [256]u8 = undefined;
                    const msg = std.fmt.bufPrint(&msgBuf, "{d:.2} fps", .{1e9 / @as(f64, @floatFromInt(timePrev.durationTo(timeNow).toNanoseconds()))}) catch unreachable;
                    timePrev = timeNow;

                    fontRender.clear();
                    fontRender.addLine(msg, .{ 20, 20 }, .{ 0, 0, 1 }, .{ 1, 1 });
                }

                commands.start();
                const renderPass = commands.beginRenderPass("main", &[_]wgpu.WGPURenderPassColorAttachment{
                    .{
                        .view = surfTexView,
                        .depthSlice = wgpu.WGPU_DEPTH_SLICE_UNDEFINED,
                        .loadOp = wgpu.WGPULoadOp_Clear,
                        .storeOp = wgpu.WGPUStoreOp_Store,
                        .clearValue = .{ .r = 0.3, .g = 0.3, .b = 0.3, .a = 1.0 },
                    },
                }, &wgpu.WGPURenderPassDepthStencilAttachment{
                    .view = depthTexture.?.view,
                    .depthLoadOp = wgpu.WGPULoadOp_Clear,
                    .depthStoreOp = wgpu.WGPUStoreOp_Store,
                    .depthClearValue = 1.0,
                });

                // renderPass.wgpuRenderPassEncoderSetPipeline(plainShader.pipeline.render);
                // renderPass.wgpuRenderPassEncoderSetVertexBuffer(0, plainVerticesBuffer.buffer, 0, plainVerticesBuffer.buffer.wgpuBufferGetSize());
                // renderPass.wgpuRenderPassEncoderSetBindGroup(0, plainBindGroup, 0, null);
                // renderPass.wgpuRenderPassEncoderDraw(3, 1, 0, 0);

                engine.scene.render(renderPass);

                fontRender.render(renderPass, .{ width, height });

                renderPass.wgpuRenderPassEncoderEnd();
                wgpu.wgpuRenderPassEncoderRelease(renderPass);

                device.submit(&commands, true);

                surface.present();
                frames += 1;
            } else |err| switch (err) {
                wgfx.AcquireTextureError.SurfaceNeedsConfigure => needReconfigure = true,
                wgfx.AcquireTextureError.SurfaceLost => break,
            }
        }
        if (needReconfigure) {
            surface.configure(.{ width, height }, wgpu.WGPUPresentMode_Immediate);
            try engine.scene.camera.setProj(&Mat4.perspective(
                sceneFovY,
                @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height)),
                sceneNear,
                sceneFar,
            ));

            wgfx.deinitObj(&depthTexture);
            depthTexture = wgfx.Texture.createFromDesc(&device, &wgpu.WGPUTextureDescriptor{
                .label = handles.stringView("Depth"),
                .format = depthStencilFormat,
                .usage = wgpu.WGPUTextureUsage_RenderAttachment,
                .size = .{ .width = width, .height = height },
            });
        }

        _ = device.device.wgpuDevicePoll(0, null);
    }

    const timeNow = std.Io.Timestamp.now(io, .awake);
    const durationSecs: f64 = @as(f64, @floatFromInt(timeStart.durationTo(timeNow).toNanoseconds())) / 1e9;
    std.debug.print("Frames: {d}, seconds: {d:.3}, FPS: {d:.3}\n", .{ frames, durationSecs, @as(f64, @floatFromInt(frames)) / durationSecs });
}

fn getWindowSize(window: *sdl.SDL_Window) !struct { u32, u32 } {
    var width: c_int = undefined;
    var height: c_int = undefined;
    if (!sdl.SDL_GetWindowSize(window, &width, &height))
        return error.SdlError;
    return .{ @intCast(width), @intCast(height) };
}

/// Converts the return value of an SDL function to an error union.
pub fn sdl_errify(value: anytype) error{SdlError}!switch (@typeInfo(@TypeOf(value))) {
    .bool => void,
    .pointer, .optional => @TypeOf(value.?),
    .int => |info| switch (info.signedness) {
        .signed => @TypeOf(@max(0, value)),
        .unsigned => @TypeOf(value),
    },
    else => @compileError("unerrifiable type: " ++ @typeName(@TypeOf(value))),
} {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => if (!value) error.SdlError,
        .pointer, .optional => value orelse error.SdlError,
        .int => |info| switch (info.signedness) {
            .signed => if (value >= 0) @max(0, value) else error.SdlError,
            .unsigned => if (value != 0) value else error.SdlError,
        },
        else => comptime unreachable,
    };
}
