const std = @import("std");
const vm = @import("vec_math.zig");
const g = @import("geom.zig");

pub fn SpatialTree(comptime N: u32, T: type, D: type) type {
    return struct {
        box: Box,
        nodes: NodesMap,
        nodeLevels: u6,

        const Node = struct {
            data: Data = undefined,
            childMask: ChildMask = 0,

            const ChildMask = @Int(.unsigned, NodesPerLevel);
        };

        pub const NodesMap = std.AutoHashMapUnmanaged(u32, Node);
        pub const Data = D;
        pub const Vec = vm.Vec(N, T);
        pub const Box = g.Box(N, T);
        pub const NodesPerLevel: u32 = 1 << N;
        pub const Self = @This();

        pub fn init(box_: *const Box, maxLevels: u6) Self {
            return .{
                .box = box_.*,
                .nodes = NodesMap.empty,
                .nodeLevels = maxLevels,
            };
        }

        pub fn clear(self: *Self, alloc: std.mem.Allocator) void {
            self.nodes.clearAndFree(alloc);
        }

        fn nodeIndex(self: *const Self, nodeBox: *const Box) u32 {
            std.debug.assert(!nodeBox.isEmpty());
            var curBox = self.box;
            var index: u32 = 1;
            var level: u6 = 0;
            lvl: while (level < self.nodeLevels) : (level += 1) {
                std.debug.assert(curBox.contains(nodeBox));
                const curCenter = curBox.center();
                var childBox: Box = curBox;
                var childIdx: u32 = 0;
                inline for (0..N) |d| {
                    if (nodeBox.max[d] <= curCenter[d]) {
                        childBox.max[d] = curCenter[d];
                    } else if (curCenter[d] <= nodeBox.min[d]) {
                        childBox.min[d] = curCenter[d];
                        childIdx |= 1 << d;
                    } else
                        break :lvl;
                }
                index = (index << N) | childIdx;
                curBox = childBox;
            }
            return index;
        }

        fn nodeBoxFromIndex(self: *const Self, nodeIdx: u32) Box {
            if (nodeIdx == 0)
                return .{};
            var shift: u32 = 32 - @clz(nodeIdx) - 1;
            std.debug.assert(shift % N == 0);
            var box = self.box;
            while (shift > 0) {
                shift -= N;
                const childIdx = nodeIdx >> @intCast(shift);
                box = getChildBox(&box, childIdx);
            }
            return box;
        }

        fn getChildBox(box: *const Box, childIdx: u32) Box {
            var curBox = box.*;
            const center = box.center();
            inline for (0..N) |d| {
                if ((childIdx & (1 << d)) == 0)
                    curBox.max[d] = center[d]
                else
                    curBox.min[d] = center[d];
            }
            return curBox;
        }

        pub fn getNode(self: *const Self, nodeInd: u32) ?*Node {
            return self.nodes.getPtr(nodeInd);
        }

        pub fn getOrAddNode(self: *Self, nodeInd: u32, initData: *const Data, alloc: std.mem.Allocator) !*Node {
            std.debug.assert(nodeInd > 0);
            var entry = try self.nodes.getOrPut(alloc, nodeInd);
            var parentInd = nodeInd;
            var childMask: Node.ChildMask = 0;
            while (!entry.found_existing) {
                entry.value_ptr.data = initData.*;
                entry.value_ptr.childMask = childMask;

                childMask = @as(Node.ChildMask, 1) << @intCast(parentInd & (NodesPerLevel - 1));
                parentInd >>= N;
                if (parentInd == 0)
                    break;
                entry = try self.nodes.getOrPut(alloc, parentInd);
            }
            if (entry.found_existing)
                entry.value_ptr.childMask |= childMask;
            // re-fetch: getOrPut calls above may have reallocated the map's storage
            return self.nodes.getPtr(nodeInd).?;
        }

        pub const NodeCallback = fn (context: anyopaque, node: *Node, nodeBox: *const Box) bool;
        pub fn forIntersectingNodes(self: *const Self, box: *const Box, context: anyopaque, callback: NodeCallback) bool {
            var itNodes = self.iterator();
            while (itNodes.next()) |nodeWithBox| {
                if (!box.intersects(&nodeWithBox.box)) {
                    itNodes.skipNodeAndChildren();
                    continue;
                }
                if (!callback(context, nodeWithBox.node, &nodeWithBox.box))
                    return false;
            }
            return true;
        }

        pub fn iterator(self: *const Self) Iterator {
            return .{
                .spatial = self,
            };
        }

        pub const Iterator = struct {
            spatial: *const Self,
            nodeIdx: u32 = 1,

            pub fn next(self: *Iterator) ?struct {node: *Node, box: Box} {
                const node = self.spatial.nodes.getPtr(self.nodeIdx) orelse return null;
                const nodeIdx = self.nodeIdx;
                self.advanceNode(node);
                return .{
                    .node = node,
                    .box = self.spatial.nodeBoxFromIndex(nodeIdx),
                };
            }

            pub fn skipNodeAndChildren(self: *Iterator) void {
                const node = self.spatial.nodes.getPtr(self.nodeIdx).?;
                self. advanceNextSibling(node);
            }

            fn advanceNode(self: *Iterator, node: *Node) void {
                if (node.childMask != 0) {
                    // descend to the first child if there exists one
                    const firstChildIdx = @ctz(node.childMask);
                    self.nodeIdx = (self.nodeIdx << N) | firstChildIdx;
                } else {
                    self.advanceNextSibling(node);
                }
            }

            fn advanceNextSibling(self: *Iterator, node: *Node) void {
                // go up until we find a node with unvisited children
                var curNode = node;
                while (true) {
                    var childIdx = self.nodeIdx & (NodesPerLevel - 1);
                    self.nodeIdx >>= N;
                    curNode = self.spatial.nodes.getPtr(self.nodeIdx) orelse return;
                    while (true) {
                        childIdx += 1;
                        if (childIdx >= NodesPerLevel)
                            break;
                        if ((curNode.childMask & (@as(Node.ChildMask, 1) << @intCast(childIdx))) != 0) {
                            self.nodeIdx = (self.nodeIdx << N) | childIdx;
                            return;
                        }
                    }
                }
            }
        };
    };
}

pub fn GeomRef(comptime N: u32, comptime T: type) type {
    return union(enum) {
        box: *Box,
        obox: *OBox,
        sphere: *Sphere,
        convex: *Convex,

        pub const Vec = vm.Vec(N, T);
        pub const Box = g.Box(N, T);
        pub const OBox = g.OrientedBox(N, T);
        pub const Sphere = g.Sphere(N, T);
        pub const Convex = g.Convex(N, T);
        pub const GJK = g.GJK(N, T);
        pub const Self = @This();

        pub fn init(comptime G: type, geom: *G) Self {
            return switch (G) {
                Box => .{.box = geom},
                OBox => .{.obox = geom},
                Sphere => .{.sphere = geom},
                Convex => .{.convex = geom},
                else => unreachable
            };
        }

        pub fn getBox(self: Self) Box {
            return switch (self) {
                inline else => |geom| geom.getBox(),
            };
        }

        pub fn intersects(self: Self, rhs: Self) bool {
            return switch (self) {
                .box => |box_| switch (rhs) {
                    .box => |rhsBox| box_.intersects(rhsBox),
                    inline else => |rhsGeom| GJK.distance(Box, box_, @TypeOf(rhsGeom.*), rhsGeom) <= Vec.Eps,
                },
                inline else => |geom| switch (rhs) {
                    inline else => |rhsGeom| GJK.distance(@TypeOf(geom.*), geom, @TypeOf(rhsGeom.*), rhsGeom) <= Vec.Eps,
                }
            };
        }
    };
}

/// A spatial tree holding arbitrary content items. Each item is mapped to a
/// geometry primitive via `toGeomRef`, which is used for indexing and
/// intersection queries; the tree itself stores and hands back the content.
/// Content equality (`==`) is required for duplicate checks and removal.
pub fn GeomTree(comptime N: u32, comptime T: type, comptime ContentType: type, comptime toGeomRef: fn (ContentType) GeomRef(N, T)) type {
    return struct {
        spatial: Spatial,
        alloc: std.mem.Allocator,

        pub const Vec = vm.Vec(N, T);
        pub const Box = g.Box(N, T);
        pub const GeomRef_ = GeomRef(N, T);
        pub const Content = ContentType;
        pub const ContentArr = std.ArrayListUnmanaged(ContentType);
        pub const Spatial = SpatialTree(N, T, ContentArr);
        pub const Self = @This();

        pub fn init(box: *const Box, maxLevels: u6, alloc_: std.mem.Allocator) Self {
            return .{
                .spatial = Spatial.init(box, maxLevels),
                .alloc = alloc_,
            };
        }

        pub fn deinit(self: *Self) void {
            var itNodes = self.spatial.nodes.valueIterator();
            while (itNodes.next()) |node| {
                node.data.deinit(self.alloc);
            }
            self.spatial.clear(self.alloc);
        }

        pub fn addContent(self: *Self, content: ContentType) !void {
            const geomBox = toGeomRef(content).getBox();
            const nodeInd = self.spatial.nodeIndex(&geomBox);
            const node = try self.spatial.getOrAddNode(nodeInd, &ContentArr.empty, self.alloc);
            std.debug.assert(std.mem.findScalar(ContentType, node.data.items, content) == null);
            try node.data.append(self.alloc, content);
        }

        pub fn removeContent(self: *Self, content: ContentType) void {
            const geomBox = toGeomRef(content).getBox();
            const nodeInd = self.spatial.nodeIndex(&geomBox);
            const node = self.spatial.getNode(nodeInd) orelse return;
            const contentIdx = std.mem.findScalar(ContentType, node.data.items, content) orelse return;
            _ = node.data.swapRemove(contentIdx);
        }

        pub const ContentCallback = fn (context: ?*anyopaque, content: ContentType) void;
        pub fn forAllContent(self: *const Self, context: ?*anyopaque, callback: ContentCallback) void {
            var itNodes = self.spatial.iterator();
            while (itNodes.next()) |nodeData| {
                for (nodeData.node.data.items) |nodeContent| {
                    callback(context, nodeContent);
                }
            }
        }

        pub fn forIntersectingContent(self: *const Self, geom: GeomRef_, context: ?*anyopaque, callback: ContentCallback) void {
            var itNodes = self.spatial.iterator();
            while (itNodes.next()) |nodeData| {
                var nodeBox = nodeData.box;
                const nodeBoxRef = GeomRef_.init(Box, &nodeBox);
                if (!geom.intersects(nodeBoxRef)) {
                    itNodes.skipNodeAndChildren();
                    continue;
                }
                for (nodeData.node.data.items) |nodeContent| {
                    if (geom.intersects(toGeomRef(nodeContent)))
                        callback(context, nodeContent);
                }
            }
        }
    };
}

const TestBox = g.Box(3, f32);

fn testBoxToGeom(b: *TestBox) GeomRef(3, f32) {
    return .{ .box = b };
}

const TestTree = GeomTree(3, f32, *TestBox, testBoxToGeom);

const TestCtx = struct {
    count: usize = 0,
};

fn testCountCb(ctx: ?*anyopaque, content: *TestBox) void {
    const c: *TestCtx = @ptrCast(@alignCast(ctx.?));
    c.count += 1;
    _ = content;
}

test "GeomTree holds arbitrary content mapped to geometry" {
    const alloc = std.testing.allocator;

    var rootBox = TestBox{ .min = .{ 0, 0, 0 }, .max = .{ 10, 10, 10 } };
    var tree = TestTree.init(&rootBox, 4, alloc);
    defer tree.deinit();

    var boxA = TestBox{ .min = .{ 1, 1, 1 }, .max = .{ 2, 2, 2 } };
    var boxB = TestBox{ .min = .{ 5, 5, 5 }, .max = .{ 6, 6, 6 } };

    try tree.addContent(&boxA);
    try tree.addContent(&boxB);

    var ctx = TestCtx{};
    tree.forAllContent(&ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 2), ctx.count);

    // a query box overlapping boxA only, not boxB
    var queryBox = TestBox{ .min = .{ 1.5, 0, 0 }, .max = .{ 10, 1.5, 1.5 } };
    const query = GeomRef(3, f32).init(TestBox, &queryBox);
    ctx = .{};
    tree.forIntersectingContent(query, &ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 1), ctx.count);

    tree.removeContent(&boxA);

    ctx = .{};
    tree.forAllContent(&ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 1), ctx.count);

    ctx = .{};
    tree.forIntersectingContent(query, &ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 0), ctx.count);
}