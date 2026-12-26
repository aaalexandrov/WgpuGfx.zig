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
            return self.nodes.getPtr(nodeInd).?;
        }

        pub const NodeCallback = fn (context: ?*anyopaque, node: *Node, nodeBox: *const Box) bool;
        pub fn forIntersectingNodes(self: *const Self, box: *const Box, context: ?*anyopaque, callback: NodeCallback) bool {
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

pub fn GeomTree(comptime N: u32, comptime T: type, comptime ContentType: type, comptime toBox: fn (ContentType) g.Box(N, T)) type {
    return struct {
        spatial: Spatial,
        alloc: std.mem.Allocator,

        pub const Vec = vm.Vec(N, T);
        pub const Box = g.Box(N, T);
        pub const GeomRef = g.GeomRef(N, T);
        pub const Content = ContentType;
        pub const ContentArr = std.ArrayListUnmanaged(ContentType);
        pub const Spatial = SpatialTree(N, T, ContentArr);
        pub const contentToBox = toBox;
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

        fn findContent(node: *Spatial.Node, content: ContentType) ?usize {
            for (node.data.items, 0..) |item, i| {
                if (std.meta.eql(item, content)) return i;
            }
            return null;
        }

        pub fn addContent(self: *Self, content: ContentType, nodeIndex: ?u32) !u32 {
            const nodeInd = nodeIndex orelse self.spatial.nodeIndex(&toBox(content));
            const node = try self.spatial.getOrAddNode(nodeInd, &ContentArr.empty, self.alloc);
            std.debug.assert(findContent(node, content) == null);
            try node.data.append(self.alloc, content);
            return nodeInd;
        }

        pub fn removeContent(self: *Self, content: ContentType, nodeIndex: ?u32) void {
            const nodeInd = nodeIndex orelse self.spatial.nodeIndex(&toBox(content));
            const node = self.spatial.getNode(nodeInd) orelse return;
            const contentIdx = findContent(node, content) orelse return;
            _ = node.data.swapRemove(contentIdx);
        }

        pub fn updateContent(self: *Self, content: ContentType, nodeIndex: u32) !u32 {
            const newNodeInd = self.spatial.nodeIndex(&toBox(content));
            if (newNodeInd != nodeIndex) {
                self.removeContent(content, nodeIndex);
                _ = try self.addContent(content, newNodeInd);
            }
            return newNodeInd;
        }

        pub fn forAllContent(self: *const Self, context: anytype, comptime callback: fn (ctx: @TypeOf(context), content: Content) void) void {
            var itNodes = self.spatial.iterator();
            while (itNodes.next()) |nodeData| {
                for (nodeData.node.data.items) |nodeContent| {
                    callback(context, nodeContent);
                }
            }
        }

        pub fn forIntersectingContentBoxes(self: *const Self, queryBox: *const Box, context: anytype, comptime callback: fn (ctx: @TypeOf(context), content: Content) void) void {
            var itNodes = self.spatial.iterator();
            while (itNodes.next()) |nodeData| {
                if (!queryBox.intersects(&nodeData.box)) {
                    itNodes.skipNodeAndChildren();
                    continue;
                }
                for (nodeData.node.data.items) |nodeContent| {
                    if (queryBox.intersects(&toBox(nodeContent)))
                        callback(context, nodeContent);
                }
            }
        }
    };
}

const TestBox = g.Box(3, f32);

fn testBoxToGeom(b: *TestBox) TestBox {
    return b.*;
}

const TestTree = GeomTree(3, f32, *TestBox, testBoxToGeom);

const TestCtx = struct {
    count: usize = 0,
};

fn testCountCb(ctx: *TestCtx, content: *TestBox) void {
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
    const queryBox = TestBox{ .min = .{ 1.5, 0, 0 }, .max = .{ 10, 1.5, 1.5 } };
    ctx = .{};
    tree.forIntersectingContentBoxes(&queryBox, &ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 1), ctx.count);

    tree.removeContent(&boxA);

    ctx = .{};
    tree.forAllContent(&ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 1), ctx.count);

    ctx = .{};
    tree.forIntersectingContentBoxes(&queryBox, &ctx, testCountCb);
    try std.testing.expectEqual(@as(usize, 0), ctx.count);
}
