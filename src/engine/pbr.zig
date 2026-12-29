const std = @import("std");
const vm = @import("../math/vec_math.zig");
const geom = @import("../math/geom.zig");

pub const Vec3 = vm.Vec(3, f32);
pub const Convex3 = geom.Convex(3, f32);

// data types for use with the pbr.wgsl shader

pub const Vertex = extern struct {
    position: [3]f32,
    normal: [3]f32,
};

pub const Transform = extern struct {
    modelMatrix: [4][4]f32 align(16),
};

pub const Material = extern struct {
    albedo: [3]f32 align(16),
    roughness: f32,
    metallic: f32,
    ao: f32,
};

pub const Light = extern struct {
    lightDirection: [3]f32 align(16),
    lightColor: [3]f32 align(16),
    ambientColor: [3]f32 align(16),
};

pub const Camera = extern struct {
    viewProjectionMatrix: [4][4]f32 align(16),
    viewPos: [3]f32 align(16),
};

pub const Mesh = struct {
    vertices: []Vertex,
    indices: []u32,

    const Self = @This();

    pub fn initFromConvex(convex: *const Convex3, smooth: bool, alloc: std.mem.Allocator) !Self {
        std.debug.assert(convex.triIndices.len % 3 == 0);
        const numTris = convex.triIndices.len / 3;

        var mesh: Self = .{
            .vertices = try alloc.alloc(Vertex, if (smooth) convex.vertices.len else numTris * 3),
            .indices = try alloc.alloc(u32, convex.triIndices.len),
        };
        errdefer {
            alloc.free(mesh.vertices);
            alloc.free(mesh.indices);
        }

        var vertexNormals: []Vec3.Simd = &.{};
        if (smooth) {
            vertexNormals = try alloc.alloc(Vec3.Simd, convex.vertices.len);
            @memset(vertexNormals, @splat(0));
        }
        defer if (smooth) alloc.free(vertexNormals);

        const interior = convex.getVerticesAverage();

        for (0..numTris) |t| {
            const ind0: u32 = convex.triIndices[t * 3 + 0];
            const ind1: u32 = convex.triIndices[t * 3 + 1];
            const ind2: u32 = convex.triIndices[t * 3 + 2];
            const p0 = convex.vertices[ind0];
            const p1 = convex.vertices[ind1];
            const p2 = convex.vertices[ind2];

            const faceNormal = Vec3.cross(p1 - p0, p2 - p0);
            const triCenter = (p0 + p1 + p2) / @as(Vec3.Simd, @splat(3));
            std.debug.assert(Vec3.dot(faceNormal, triCenter - interior) > 0);

            if (smooth) {
                vertexNormals[ind0] += faceNormal;
                vertexNormals[ind1] += faceNormal;
                vertexNormals[ind2] += faceNormal;
                mesh.indices[t * 3 + 0] = ind0;
                mesh.indices[t * 3 + 1] = ind1;
                mesh.indices[t * 3 + 2] = ind2;
            } else {
                const normal = Vec3.normalize(faceNormal);
                const base: u32 = @intCast(t * 3);
                mesh.vertices[base + 0] = .{ .position = Vec3.store(p0), .normal = Vec3.store(normal) };
                mesh.vertices[base + 1] = .{ .position = Vec3.store(p1), .normal = Vec3.store(normal) };
                mesh.vertices[base + 2] = .{ .position = Vec3.store(p2), .normal = Vec3.store(normal) };
                mesh.indices[t * 3 + 0] = base + 0;
                mesh.indices[t * 3 + 1] = base + 1;
                mesh.indices[t * 3 + 2] = base + 2;
            }
        }

        if (smooth) {
            for (convex.vertices, mesh.vertices, vertexNormals) |position, *vertex, normal| {
                vertex.* = .{
                    .position = Vec3.store(position),
                    .normal = Vec3.store(Vec3.normalize(normal)),
                };
            }
        }

        return mesh;
    }

    pub fn deinit(self: *Self, alloc: std.mem.Allocator) void {
        alloc.free(self.vertices);
        alloc.free(self.indices);
    }
};
