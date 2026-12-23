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
const Quat = vm.Quat(f32);
const Transform = eng.Transform;

const sceneFovY = std.math.degreesToRadians(60);
const sceneNear: f32 = 0.1;
const sceneFar: f32 = 500.0;

const CubeMesh = struct {
    vertices: [24]pbr.Vertex,
    indices: [36]u32,
};

fn makeCube(size: f32, alloc: std.mem.Allocator) !CubeMesh {
    const h = size * 0.5;
    const box: eng.Box3 = .{
        .min = Vec3.splat(-h),
        .max = Vec3.splat(h),
    };
    var convex = try eng.Convex3.initFromBox(&box, alloc);
    defer convex.deinit(alloc);

    var res: CubeMesh = undefined;
    for (0..3) |d| {
        for (0..2) |side| {
            const baseInd = (d * 2 + side) * 6;
            const baseVertInd: u32 = @intCast((d * 2 + side) * 4);
            const normal = Vec3.cardinal(@intCast(d), if (side == 0) -1 else 1);
            res.vertices[baseVertInd + 0] = .{ .position = convex.vertices[convex.triIndices[baseInd + 0]], .normal = normal };
            res.vertices[baseVertInd + 1] = .{ .position = convex.vertices[convex.triIndices[baseInd + 1]], .normal = normal };
            res.vertices[baseVertInd + 2] = .{ .position = convex.vertices[convex.triIndices[baseInd + 2]], .normal = normal };
            res.vertices[baseVertInd + 3] = .{ .position = convex.vertices[convex.triIndices[baseInd + 3]], .normal = normal };

            res.indices[baseInd + 0] = baseVertInd + 0;
            res.indices[baseInd + 1] = baseVertInd + 1;
            res.indices[baseInd + 2] = baseVertInd + 2;

            res.indices[baseInd + 3] = baseVertInd + 3;
            res.indices[baseInd + 4] = baseVertInd + 2;
            res.indices[baseInd + 5] = baseVertInd + 1;
        }
    }

    return res;
}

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
    const cube = try makeCube(1.0, alloc);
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

    var fontShader = try wgfx.Shader.createRendering(
        &device,
        "data/plain.wgsl",
        &[_]wgpu.WGPUVertexBufferLayout{
            wgfx.getVertexBufferLayout(font.FontVertexPosColorUv),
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

    var engine: eng.Engine = try eng.Engine.init(&device, &eng.Box3{ .min = eng.Vec3.splat(-100.0), .max = eng.Vec3.splat(100) }, "data/pbr.wgsl", surface.format, depthStencilFormat);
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

    var fontRender = try font.FontRender.init(&device, "data/font_rgba_10x20.png", &fontShader, &linearRepeatSampler);
    defer fontRender.deinit();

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
                    const timeDelta = durationToSeconds(f64, timePrev.durationTo(timeNow));

                    const camDelta = pollCameraChange(@floatCast(timeDelta));
                    try engine.scene.camera.setTransform(&engine.scene.camera.transform.compose(&camDelta));

                    var msgBuf: [256]u8 = undefined;
                    const msg = std.fmt.bufPrint(&msgBuf, "{d:.2} fps", .{1.0 / timeDelta}) catch unreachable;
                    timePrev = timeNow;

                    fontRender.clear();
                    fontRender.addLine(msg, .{ 20, 20 }, .{ 1, 1, 0 }, .{ 1, 1 });
                }

                commands.start();
                const renderPass = commands.beginRenderPass("main", &[_]wgpu.WGPURenderPassColorAttachment{
                    .{
                        .view = surfTexView,
                        .depthSlice = wgpu.WGPU_DEPTH_SLICE_UNDEFINED,
                        .loadOp = wgpu.WGPULoadOp_Clear,
                        .storeOp = wgpu.WGPUStoreOp_Store,
                        .clearValue = .{ .r = 0.0, .g = 0.0, .b = 1, .a = 1.0 },
                    },
                }, &wgpu.WGPURenderPassDepthStencilAttachment{
                    .view = depthTexture.?.view,
                    .depthLoadOp = wgpu.WGPULoadOp_Clear,
                    .depthStoreOp = wgpu.WGPUStoreOp_Store,
                    .depthClearValue = 1.0,
                });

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

fn durationToSeconds(comptime T: type, duration: std.Io.Duration) T {
    return @as(T, @floatFromInt(duration.toNanoseconds())) / @as(T, @floatFromInt(std.time.ns_per_s));
}

fn pollCameraChange(timeDelta: f32) eng.Transform {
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
