// data types for use with the pbr.wgsl shader

pub const Vertex = extern struct {
    position: [3]f32,
    normal: [3]f32,
};

pub const Transform = extern struct {
    modelMatrix: [4][4]f32,
    normalMatrix: [3][3]f32,
    pad_: f32 = 0,
};

pub const Material = extern struct {
    albedo: [3]f32,
    roughness: f32,
    metallic: f32,
    ao: f32,
};

pub const Light = extern struct {
    lightDirection: [3]f32,
    lightColor: [3]f32,    
    ambientColor: [3]f32,  
};

pub const Camera = extern struct {
    viewProjectionMatrix: [4][4]f32,
    viewPos: [3]f32,       
};