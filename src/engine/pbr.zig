// data types for use with the pbr.wgsl shader

pub const Vertex = struct {
    position: [3]f32,
    normal: [3]f32,
};

pub const Transform = struct {
    modelMatrix: [4][4]f32,
    normalMatrix: [3][3]f32,
};

pub const Material = struct {
    albedo: [3]f32,
    roughness: f32,
    metallic: f32,
    ao: f32,
};

pub const Light = struct {
    lightDirection: [3]f32,
    lightColor: [3]f32,    
    ambientColor: [3]f32,  
};

pub const Camera = struct {
    viewProjectionMatrix: [4][4]f32,
    viewPos: [3]f32,       
};