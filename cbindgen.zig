const std = @import("std");

// only for single words, not for multiple words like camelCase or snake_case
pub const Case = enum {
    lower, Capital, iNVERTED, UPPER,
};

pub const GenerateOptions = struct {
    /// A list of prefixes known to be included in the translated C code.
    /// This is case-sensitive, and only applies to the beginning of a top-level name!
    known_prefixes: []const []const u8 = &.{},
    
    /// Forces all namespaces to have a certain casing, per the first few characters of this string:
    /// - lower, lower-lower ("l", "lower"): the entire string is lowercase, the default per Zig's [style guide](https://ziglang.org/documentation/master/#Style-Guide)
    /// - UPPER, UPPER-UPPER ("U", "UPPER"): the entire string is uppercase
    /// - UPPER-lower ("Capital"): the first character is uppercase, the rest are lowercase
    /// - lower-UPPER ("iNVERTED"): the first character is lowercase, the rest are uppercase
    /// - empty (""): the name is sliced from the source code unmodified, although it is undefined which casing will be used
    /// 
    /// This string must only contain ascii characters for the parsing to work.
    namespace_case: []const u8 = "lower",
    
    /// Used to distinguish sub-namespaces within top-level names.
    /// If zero-length, then sub-namespaces won't be searched for.
    namespace_separator: []const u8 = "_",
    
    /// The module name of translated C code within the generated module,
    /// and of the returned translated C module.
    translated_c_module_name: []const u8 = "_ZIG_TRANSLATED_C",
    
    /// The minimum number of elements a namespace must have to be a namespace.
    /// It is recommended to keep this value above 1, otherwise unique names will be split into namespaces.
    min_namespace_size: u32 = 3,
    
    /// If sub-namespaces are considered equal case-sensitively or not.
    /// If false, then the names "foo_bar" and "FOO_BAR" are in the same namespace.
    /// The casing of the namespace itself depends on the `namespace_case` option.
    case_sensitive_namespaces: bool = false,
    
    /// If true, then any name without a prefix in `known_prefixes` is ignored.
    ignore_unknown_prefixes: bool = false,
    
    /// If true, then all top-level names starting with an underscore are ignored.
    ignore_file_level_underscore_prefix: bool = true,
    
    /// If true, then all top-level names ending with an underscore are ignored.
    ignore_file_level_underscore_suffix: bool = true,
    
    /// If true, then all top-level names starting with the following prefixes are ignored:
    /// "struct_", "union_", "enum_".
    /// This is usually an artifact of Zig's C translation that causes namespace conflicts.
    ignore_c_typedef_prefixes: bool = true,

    /// Adds an Options step to the build.
    pub fn addOptions(self: @This(), b: *std.Build) *std.Build.Step.Options {
        const opt = b.addOptions();
        inline for (@typeInfo(@This()).@"struct".fields) |field| {
            opt.addOption(field.type, field.name, @field(self, field.name));
        }
        return opt;
    }
};

pub const GenerateResult = struct {
    /// The step which generates the bindings module.
    step: *std.Build.Step,

    /// The module of generated bindings.
    /// It imports `translated_c_module`,
    /// uses optimization and target from the provided `TranslateC` step.
    bindings_module: *std.Build.Module,

    /// The source file of the generated bindings.
    /// NOTE: depends on `translated_c_module` using `translated_c_module_name`,
    /// make sure to add it as an import wherever this file is used.
    bindings_file: std.Build.LazyPath,
    
    /// The module of translated C code for use in imports.
    /// Thinly wraps the `translate_c_file`.
    translated_c_module: *std.Build.Module,
    
    /// The Zig source file of translated C code from the provided `TranslateC` step.
    translated_c_file: std.Build.LazyPath,
};

pub fn generateBindings(b: *std.Build, translated_c: *std.Build.Step.TranslateC, gen_options: GenerateOptions) GenerateResult {
    var result: GenerateResult = undefined;
    result.translated_c_file = translated_c.getOutput();

    result.translated_c_module = b.createModule(.{
        .root_source_file = result.translated_c_file,
    });
    const opt = gen_options.addOptions(b);

    const this_src = @src();
    const exe = b.addExecutable(.{
        .name = "bindgen",
        .root_module = b.createModule(.{
            .target = b.graph.host,
            .optimize = .Debug, // faster compilation, safety checks
            .root_source_file = b.path(this_src.file), // this may not work if this file is inside a module
        }),
    });
    exe.root_module.addOptions("options", opt);
    exe.root_module.addImport("C", result.translated_c_module);
    
    const gen_exe = b.addRunArtifact(exe);
    result.bindings_file = gen_exe.captureStdOut(); // sets gen_exe.captured_stdout internally, needs to run first
    // need to make output file name end in .zig so build system recognizes it as source code
    // this would otherwise cause @import to fail without identifying this as the root of the problem
    // const gen_original_filename = gen_exe.captured_stdout.?.basename;
    // const gen_output_filename = b.allocator.alloc(u8, gen_original_filename.len + 4) catch @panic("OOM");
    // @memcpy(gen_output_filename[0..gen_original_filename.len], gen_original_filename);
    // @memcpy(gen_output_filename[gen_original_filename.len..], ".zig");
    // gen_exe.captured_stdout.?.basename = gen_output_filename;
    gen_exe.captured_stdout.?.basename = "stdout.zig";

    result.bindings_module = b.createModule(.{
        .root_source_file = result.bindings_file,
        .link_libc = true, // required for using translated C code
    });
    result.bindings_module.addImport(gen_options.translated_c_module_name, result.translated_c_module);

    result.step = &gen_exe.step;

    return result;
}




// IMPLEMENTATION BELOW

/// The translated C file as a zig module
const C = @import("C");
/// TypeInfo of the translated C code
const CINFO = @typeInfo(C).@"struct";
/// The translated C file as zig source code
const CSRC = @embedFile("C");

const ZIG_KEYWORDS = std.zig.Token.keywords;
const ZIG_LINE_STARTS = [_][]const u8{
    "const ",
    "pub const ",
    "fn ",
    "pub fn ",
    "inline fn ",
    "extern fn ",
    "pub inline fn ",
    "pub extern fn ",
};
const C_STRUCT_PREFIXES = [_][]const u8{
    "struct_", "union_", "enum_", 
};

const options = @import("options");
const TOP_LEVEL_PREFIXES: []const []const u8 = options.known_prefixes;
const C_NAMESPACE: []const u8 = options.translated_c_module_name;
const SEP: []const u8 = options.namespace_separator; //if (options.namespace_separator.len > 0) options.namespace_separator else "_";
const CASE_SENSITIVE = options.case_sensitive_namespaces;
const MIN_NS_SIZE: u32 = @max(1, options.min_namespace_size);
const NAMESPACE_CASE: ?Case = blk: {
    if (options.namespace_case.len == 0) break :blk null;
    if (options.namespace_case.len == 1) {
        break :blk if (std.ascii.isUpper(options.namespace_case[0])) Case.UPPER else Case.lower;
    }
    // some cursed bit packing
    const id: u2 = @bitCast(packed struct{ first: bool, second: bool}{
        .first = std.ascii.isUpper(options.namespace_case[0]),
        .second = std.ascii.isUpper(options.namespace_case[1]),
    });
    break :blk @as(Case, @enumFromInt(id));
};

const Allocator = std.mem.Allocator;

/// Adds ns to the nslist and removes ns prefix from name.
/// NOTE: name, if provided, must start with ns!
fn push_ns(nslist: *[][]const u8, ns: []const u8, name: ?*[]const u8) void {
    const idx = nslist.len;
    if (idx >= _nsbuf.len) @panic("Exceeded maximum namespacing depth!");
    nslist.len += 1;
    nslist.*[idx] = ns;
    if (name) |n| {
        if (ns.len > n.len) @panic("Namespace prefix exceeded length of name!");
        n.* = n.*[ns.len..];
        // remove namespace separator, if it immediately follows the removed namespace
        if (std.mem.startsWith(u8, n.*, SEP)) {
            n.* = n.*[SEP.len..]; // this works even if SEP is zero-length
        }
    }
}

var _nsbuf: [256][]const u8 = undefined;
/// Splits a name into its namespaces.
/// The last element of the list is a declaration within a namespace, not a namespace itself.
/// NOTE: Returned list is global-static, but its contents are slices of the given string.
fn split_by_ns(name: []const u8) []const []const u8 {
    var buf = name;
    var nslist: [][]const u8 = _nsbuf[0..0];

    for (TOP_LEVEL_PREFIXES) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) {
            push_ns(&nslist, prefix, &buf);
            break;
        }
    }

    // SEP of zero length means don't search for sub-namespaces.
    if (SEP.len == 0) {
        if (buf.len > 0) {
            push_ns(&nslist, buf, null);
        }
        return nslist;
    }
    // WARNING: the following code loops forever if SEP is zero-length, so must return early anyways

    // while a namespace separator is found
    var search_start: usize = 0;
    while (std.mem.indexOfPosLinear(u8, buf, search_start, SEP)) |sep_idx| {
        // If the prefix is the last thing in the string, then it doesn't prefix anything, and is not a namespace.
        // if (sep_idx+SEP.len >= buf.len) break;
        const prefix = buf[0..sep_idx];
        if (prefix.len == 0) {
            // then SEP was at the start, use it as part of the name
            search_start += SEP.len;
            continue;
        }
        search_start = 0; // reset search location if name is found
        // check if string only contains SEP after this, in that case just use the rest of buf.
        var i: usize = sep_idx;
        while (i < buf.len) {
            if (!std.mem.eql(u8, buf[i..(i+SEP.len)], SEP)) break;
            i += SEP.len;
        }
        if (i >= buf.len) push_ns(&nslist, buf, &buf) // name ends in potentially many SEP, so use the name literally
        else push_ns(&nslist, prefix, &buf);
    }

    // If buffer still has data, push it as the last name in the namespace
    if (buf.len > 0) {
        push_ns(&nslist, buf, null);
    }

    return nslist;
}

/// Enlarges name slice to the left until it contains the prefix.
/// This will panic if name does not contain the prefix to the left.
fn recover_prefix(name: []const u8, prefix: []const u8) []const u8 {
    // Since there is no way to know how many namespace separators are between name and sep,
    // just sweep backwards until the prefix is found.
    for (0..(1 + prefix.len + _nsbuf.len*SEP.len)) |step| {
        const offset = step + prefix.len;
        const new_name = @as([*]const u8, @ptrFromInt((@intFromPtr(name.ptr) - offset)))[0..(offset + name.len)];
        if (namespace_equals(prefix, new_name[0..prefix.len])) {
            return new_name;
        }
    }
    std.debug.panic("Searching to recover prefix {s} in node named {s}, but the prefix was not found.\n", .{prefix, name});
}

const TreeNode = struct {
    name: []const u8,
    top_level_name: ?[]const u8,
    next_sibling: ?*TreeNode = null, // forms singly linked list of siblings
    child: ?*TreeNode = null, // Points to head of child list
    //parent: *TreeNode, // Points to parent's child pointer
    // NOTE: using parent_child pointer instead of pointer to parent b/c pointer to pointer means head of list can be a regular pointer, not a TreeNode

    const Self = @This();

    /// Creates a new node BUT DOES NOT ADD IT TO PARENT'S CHILD LIST.
    pub fn init(alloc: Allocator, name: []const u8, top_level_name: ?[]const u8) !*Self {
        const self = try alloc.create(Self);
        self.* = .{
            .name = name,
            .top_level_name = top_level_name,
        };
        return self;
    }

    pub fn deinit(self: *Self, alloc: Allocator) void {
        alloc.destroy(self);
    }

    /// Finds the first sibling with a conflicting name, if it is present
    fn find_name_conflict(self: *const Self, parent: *Self) ?*TreeNode {
        var sibling: ?*TreeNode = parent.child;
        while (sibling) |node| : (sibling = node.next_sibling) {
            if (node == self) continue;
            if (((self.child != null and node.child != null) and namespace_equals(self.name, node.name))
                or std.mem.eql(u8, self.name, node.name)
            ) return node;
        }
        return null;
    }

    /// Links self's child list to the *end* of sibling's child list
    pub fn add_children_to_sibling(self: *Self, sibling: *Self) void {
        var last_child_ptr: *?*TreeNode = &sibling.child;
        var child = sibling.child;
        while(child) |node| : (child = node.next_sibling) {
            if (node.next_sibling == null) last_child_ptr = &node.next_sibling;
        }
        last_child_ptr.* = self.child;
        self.child = null;
    }

    /// Adds list of self.child in place of self in parent's child list using ptr_to_self.
    /// Returns true if the parent's list was modified in a way that affects iteration.
    pub fn add_children_to_parent_in_place(self: *Self, parent: *Self, ptr_to_self: *?*Self) bool {
        var last_child: ?*TreeNode = null;
        var child = self.child;
        while(child) |node| : (child = node.next_sibling) {
            // don't remove prefix if node name is its top level name (this would cause a panic in `recover_prefix`)
            if (node.top_level_name == null or node.name.ptr != node.top_level_name.?.ptr or node.name.len != node.top_level_name.?.len) {
                const new_name = recover_prefix(node.name, self.name);
                node.name = new_name;
            }
            if (node.next_sibling == null) last_child = node;
        }

        if (last_child) |last| { // then there was at least one child
            // unlink self and link child list in self's place
            ptr_to_self.* = self.child;
            last.next_sibling = self.next_sibling;
            // make ptr_to_self.*.next_sibling == self.next_sibling, in case outer iteration loop depends on self.next_sibling
            self.next_sibling = self.child;
            
            self.child = null; // clear this node's child list to maintain tree invariant of nodes only having one parent
            return true;
        } else if (self.top_level_name == null) { // no children, just unlink self if not a declaration
            std.debug.print("Node {s}.{s} was a namespace with no children. This isn't harmful, but suggests that a bug exists.\n", .{parent.name, self.name});
            ptr_to_self.* = self.next_sibling;
            return false;
        }
        return false;
    }

    /// Collapses namespaces if necessary, depth-first,
    /// returning true if the collapse added children to the parent.
    /// 
    /// If this returns true, the parent's iteration over children should restart, as new name conflicts may have arisen.
    /// 
    /// May add children to the node or its parent, depending on the context.
    pub fn collapse_namespace_recursive(self: *Self, parent: *Self, ptr_to_self: *?*Self) bool {
        if ((self.top_level_name != null) and (self.child != null)) {
            std.debug.panic("Node with name {s} ({s}) is {s} declaration/namespace\n", .{
                self.name, self.top_level_name orelse "namespace", if (self.child) |_| "both" else "neither"
            });
        }
        if (ptr_to_self.* != self) std.debug.panic("Node with name '{s}' got bad ptr_to_self, which points to '{s}'", .{
            self.name, if (ptr_to_self.*) |other| other.name else "null"
        });

        var child_count: usize = 0;
        var child: ?*TreeNode = self.child;
        var ptr_to_child: *?*TreeNode = &self.child;
        while(child) |node| {
            child_count +|= 1;
            if(node.collapse_namespace_recursive(self, ptr_to_child)) {
                // restart iteration in case prior nodes need to be collapsed due to this node collapsing
                child_count = 0;
                child = self.child; 
                ptr_to_child = &self.child;
            } else {
                if (ptr_to_child.* == node) {
                    child = node.next_sibling;
                    ptr_to_child = &node.next_sibling;
                } else {
                    child = ptr_to_child.*;
                }
            }
        }

        // If too small to be a namespace, but is a namespace, add all children to parent.
        // This returns early if self was removed from parent's child list.
        // The return value is true if self had child nodes to add to the parent, introducing new potential name conflicts.
        // The return value is false if self was removed without 
        if (child_count < MIN_NS_SIZE) {
            return self.add_children_to_parent_in_place(parent, ptr_to_self);
        }

        // check collapse condition after all new children are (potentially) added to self
        // and their names changed (since prefix recovery must be done depth-first)
        const maybe_conflict = self.find_name_conflict(parent);

        // Collapse cases, checked in order:
        // - conflicting node == null: nothing happens, return false
        //
        // - conflicting node is namespace and self is namespace: add all children to conflicting node, and remove self from parent, returning true
        //      - Although no new nodes are added to the parent, if the conflicting node was earlier in iteration, it must be checked again for new potential conflicts.
        //
        // - conflicting node is namespace and self is declaration: do nothing, since the other node will handle the above case, returning false
        //      - Following the logic of namespaces, the declaration would be an empty name in the namespace, but empty names are not allowed.
        //
        // - conflicting node is declaration and self is namespace: add all children to parent recovering their name prefix, and remove self from parent
        //      - This resolves the conflict by removing a level of namespacing, which isn't ideal, but is necessary to avoid discarding information
        //
        // - conflicting node is declaration and self is declaration: panic, this should not be possible given that all declarations should have unique names

        if (maybe_conflict) |conflict| {
            if (conflict.child) |_| { // conflict is namespace
                if (self.child) |_| { // add self's children to conflict
                    self.add_children_to_sibling(conflict);
                    // unlink self from parent
                    ptr_to_self.* = self.next_sibling;
                    return true;
                } else if (self.top_level_name) |_| {
                    // the other node should catch this one
                    return false;
                }
            } else if (conflict.top_level_name) |_| { // conflict is declaration
                if (self.child) |_| {
                    return self.add_children_to_parent_in_place(parent, ptr_to_self);
                } else if (self.top_level_name) |_| {
                    std.debug.panic("Found two nodes with same declaration name in the same namespace: {s}.{s}\n", .{parent.name, self.name});
                }
            }
        }
        return false;
    }

    pub fn add_child(self: *Self, child: *TreeNode) void {
        child.next_sibling = self.child;
        self.child = child;
    }

    pub fn add_sibling(self: *Self, sibling: *TreeNode) void {
        sibling.next_sibling = self.next_sibling;
        self.next_sibling = sibling;
    }

    /// If one of this node's children matches the given name. Returns the child which matches.
    pub fn get_child_with_name(self: *const Self, name: []const u8, require_namespace: bool) ?*TreeNode {
        var cur: ?*Self = self.child;
        while (cur) |node| {
            if (namespace_equals(name, node.name) and (node.top_level_name == null or !require_namespace)) {
                return node;
            }
            cur = node.next_sibling;
        }
        return null;
    }


    fn write_indent(writer: *std.Io.Writer, indent: isize) !void {
        if (indent > 0) {
            for(0..@bitCast(indent)) |_| try writer.writeAll("    ");
        }
    }
    fn is_invalid_field(name: []const u8) bool {
        return (!std.zig.isValidId(name)) or std.zig.isPrimitive(name);
    }
    pub fn write_code(self: *const Self, writer: *std.Io.Writer, indent: isize) !void {
        if ((self.top_level_name == null) == (self.child == null)) {
            std.debug.print("Node with name {s} ({s}) is {s} declaration/namespace\n", .{
                self.name, self.top_level_name orelse "namespace", if (self.child) |_| "both" else "neither"
            });
            return error.NamespacingError;
        }
        if (self.top_level_name) |tln| {
            // then node links to a declaration
            try write_indent(writer, indent);
            try writer.writeAll("pub const ");
            if (is_invalid_field(self.name)) {
                if (self.name.len == 0) @panic("Encountered node with invalid, zero-length name.");
                try writer.writeAll("@\"");
                try writer.writeAll(self.name);
                try writer.writeByte('\"');
            } else {
                try writer.writeAll(self.name);
            }
            try writer.writeAll(" = ");
            try writer.writeAll(C_NAMESPACE);
            try writer.writeByte('.');
            try writer.writeAll(tln);
            try writer.writeAll(";\n");
        }

        if (self.child) |_| {
            // then node is a namespace
            
            const ns_name = namespace_name(self.name);

            try write_indent(writer, indent);
            try writer.writeAll("pub const ");
            if (is_invalid_field(ns_name)) {
                if (self.name.len == 0) @panic("Encountered node with invalid, zero-length name.");
                try writer.writeAll("@\"");
                try writer.writeAll(ns_name);
                try writer.writeByte('\"');
            } else {
                try writer.writeAll(ns_name);
            }
            try writer.writeAll(" = struct {\n");
            
            var child = self.child;
            while(child) |node| {
                try node.write_code(writer, indent+|1);
                child = node.next_sibling;
            }

            try write_indent(writer, indent);
            try writer.writeAll("};\n");
        }
    }
};

inline fn namespace_equals(a: []const u8, b: []const u8) bool {
    return if (comptime CASE_SENSITIVE)
        std.mem.eql(u8, a, b)
    else
        std.ascii.eqlIgnoreCase(a, b);
}

fn trie_insert_all(alloc: Allocator, top_level_name: []const u8, nslist: []const []const u8, parent: *TreeNode) !void {
    var nsidx: usize = 0;
    var cur: *TreeNode = parent;
    while (cur.get_child_with_name(nslist[nsidx], true)) |node| {
        cur = node;
        nsidx += 1;
        if (nsidx >= nslist.len) {
            if (node.top_level_name) |othername| {
                if (std.mem.eql(u8, top_level_name, othername)) {
                    @panic("Two top-level identifiers have the exact same name. This should not be possible with translated C code, yet here we are.");
                }
            }
            // full name is already in the tree as branch, add sibling to existing node as leaf
            // this condition will be checked later:
            // - If scoped names (not top level) are exactly equivalent, then the other node's namespace will be collapsed
            // - For example, consider an enum defined as LIB_ENUM with constants LIB_ENUM_A, LIB_ENUM_B:
            // - Without modification, LIB_ENUM would have two entries (one for the type definition, and one for the constants), which is invald:
            //   - LIB: namespace
            //     - ENUM: int type
            //     - ENUM: namespace
            //       - A: int constant
            //       - B: int constant
            // - What the check does is collapse the namespace, but keep the definition:
            //   - LIB: namespace
            //     - ENUM: int type
            //     - ENUM_A: int constant
            //     - ENUM_B: int constant
            const self = try TreeNode.init(alloc, nslist[nslist.len-1], top_level_name);
            cur.add_sibling(self);
            return;
        }
    }
    // Now, cur is a node which matches the maximal amount of namespaces of nslist.
    // right now, `name_equals(cur.name, nslist[nsidx-1])` is true
    // Any remaining entries in nslist should be added as children to cur.
    for (nsidx..nslist.len) |i| {
        const node = try TreeNode.init(alloc, nslist[i], if (i+1 == nslist.len) top_level_name else null);
        cur.add_child(node);
        cur = node;
    }
}

fn parse_zig_decl_name(line: []const u8) ?[]const u8 {
    for (ZIG_LINE_STARTS) |start| {
        if (std.mem.startsWith(u8, line, start)) {
            // look for whitespace or left paren
            const name_end = std.mem.indexOfAnyPos(u8, line, start.len, " (\t\n\r") orelse line.len;
            return line[start.len..name_end];
        }
    }
    return null;
}

var _ns_name: [1024]u8 = undefined;
fn namespace_name(name: []const u8) []const u8 {
    if (NAMESPACE_CASE) |case| {
        switch (case) {
            .lower => {
                return std.ascii.lowerString(&_ns_name, name);
            },
            .Capital => {
                var newname = std.ascii.lowerString(&_ns_name, name);
                newname[0] = std.ascii.toUpper(name[0]);
                return newname;
            },
            .iNVERTED => { // why
                var newname = std.ascii.upperString(&_ns_name, name);
                newname[0] = std.ascii.toLower(name[0]);
                return newname;
            },
            .UPPER => {
                return std.ascii.allocUpperString(&_ns_name, name);
            }
        }
    }
    return name;
}

// Placeholder value for file-level names that are duplicated (name conflict)
var DUPLICATE_ENTRY_REMOVED = TreeNode{
    .name = "",
    .top_level_name = null,
};
fn add_file_level_node(file_level_names: *std.StringArrayHashMap(*TreeNode), node: *TreeNode) !void {

    if (node.child != null) {
        // change node's name to namespace_name
        const ns_name = namespace_name(node.name);
        if (ns_name.ptr != node.name.ptr) {
            // just mooch off of the allocator
            const new_name = try file_level_names.allocator.alloc(u8, ns_name.len);
            @memcpy(new_name, ns_name);
            node.name = new_name;
        }
    }

    const result = try file_level_names.getOrPut(node.name);

    if (result.found_existing) {
        std.debug.print("Conflicting file-level name '{s}': ", .{node.name});
        var current_top_level = false;
        if (result.value_ptr.*.top_level_name) |tln| {
            for (TOP_LEVEL_PREFIXES) |prefix| {
                if (std.mem.startsWith(u8, tln, prefix)) {
                    current_top_level = true;
                    break;
                }
            }
        }
        var node_top_level = false;
        if (node.top_level_name) |tln| {
            for (TOP_LEVEL_PREFIXES) |prefix| {
                if (std.mem.startsWith(u8, tln, prefix)) {
                    node_top_level = true;
                    break;
                }
            }
        }
        if (current_top_level == node_top_level) {
            result.value_ptr.* = &DUPLICATE_ENTRY_REMOVED;
            std.debug.print("removed duplicates\n", .{});
        } else if (node_top_level) {
            std.debug.print("resolved to '{s}' with top-level prefix\n", .{node.top_level_name.?});
            result.value_ptr.* = node;
        } else {
            std.debug.print("resolved to '{s}' with top-level prefix\n", .{result.value_ptr.*.top_level_name.?});
        }
    } else {
        result.value_ptr.* = node;
    }
}

pub fn main() !void {
    var GPA = std.heap.GeneralPurposeAllocator(.{}){};
    var arena = std.heap.ArenaAllocator.init(GPA.allocator());
    defer arena.deinit();
    var alloc = arena.allocator();

    var _buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&_buf);
    var writer = &out.interface;

    var all_decls = try alloc.alloc([]const u8, CINFO.decls.len);
    @setEvalBranchQuota(100_000_000);
    inline for (CINFO.decls, 0..) |decl, i| {
        // const info = @typeInfo(@TypeOf(@field(C, decl.name)));
        // push_decl(&all_decls, decl, info);
        all_decls[i] = decl.name[0..];
    }
    // try DECLS_LOOKUP.ensureTotalCapacity(alloc, 2*CINFO.decls.len);
    // for (all_decls) |name| {
    //     try DECLS_LOOKUP.put(alloc, name, {});
    // }

    var ignored_decls = std.StringHashMap(void).init(alloc);
    try ignored_decls.ensureTotalCapacity(@truncate(all_decls.len));
    var reader = std.Io.Reader.fixed(CSRC);
    ignore_loop: while (try reader.takeDelimiter('\n')) |line| {
        if (parse_zig_decl_name(line)) |name| {
            if (std.mem.indexOfPosLinear(u8, line, 0, "@compileError")) |_| {
                try ignored_decls.put(name, {});
                continue :ignore_loop;
            }
            if (options.ignore_c_typedef_prefixes) {
                for (C_STRUCT_PREFIXES) |prefix| {
                    if (std.mem.startsWith(u8, name, prefix)) {
                        try ignored_decls.put(name, {});
                        continue :ignore_loop;
                    }
                }
            }
            // if (options.ignore_unknown_prefixes) {
            //     top_level: {
            //         for (TOP_LEVEL_PREFIXES) |prefix| {
            //             if (std.mem.startsWith(u8, name, prefix)) break :top_level;
            //         }
            //         // only run if matching no known prefixes
            //         try ignored_decls.put(name, {});
            //     }
            // }

            // if (std.mem.startsWith(u8, line, ZIG_LINE_STARTS[4]) or std.mem.startsWith(u8, line, ZIG_LINE_STARTS[6])) {
            //     // only care about inline functions
            //     if (parse_zig_function_arguments(line)) |args| {
            //         for (args) |arg| {
            //             // treat function arguments like top-level declarations, because they shadow outer scope variables
            //             try DECLS_LOOKUP.put(alloc, arg, {});
            //         }
            //     }
            // }
        }
    }

    var root = TreeNode{
        .name = "",
        .top_level_name = null,
    };

    // Split all declarations into namespaces
    // and add to prefix tree
    for (all_decls) |decl| {
        // simply ignore all declarations which would cause a compilation error
        if (ignored_decls.contains(decl)) continue;
        const decl_nslist = split_by_ns(decl);
        try trie_insert_all(alloc, decl, decl_nslist, &root);
    }

    // root.debug_print(-1);

    // Collapse namespaces if necessary
    // This modifies the tree structure
    var top_level_node: ?*TreeNode = root.child;
    var ptr_to_node: *?*TreeNode = &root.child;
    while (top_level_node) |topnode| {
        if(topnode.collapse_namespace_recursive(&root, ptr_to_node)) {
            // restart iteration in case prior nodes need to be checked due to this node collapsing
            top_level_node = root.child;
            ptr_to_node = &root.child;
        } else {
            if (ptr_to_node.* == topnode) {
                top_level_node = topnode.next_sibling;
                ptr_to_node = &topnode.next_sibling;
            } else {
                top_level_node = ptr_to_node.*;
            }
        }
    }
    
    // Add all nodes which are only in 1 level of namespacing become the file-level namespace
    var file_level_names = std.StringArrayHashMap(*TreeNode).init(alloc); // maps top_level_name to TreeNode
    var n_file_level: u32 = 0;
    // allocate once to eliminate wasted reallocations
    top_level_node = root.child;
    while (top_level_node) |topnode| : (top_level_node = topnode.next_sibling) {
        var child = topnode.child;

        while (child) |node| : (child = node.next_sibling) {
            n_file_level += 1;
        }
    }
    try file_level_names.ensureUnusedCapacity(n_file_level);

    

    // iterate again to populate the map
    top_level_node = root.child;
    while (top_level_node) |topnode| : (top_level_node = topnode.next_sibling) {
        if (options.ignore_file_level_underscore_prefix and std.mem.startsWith(u8, topnode.name, "_")) {
            continue;
        }
        if (options.ignore_file_level_underscore_suffix and std.mem.endsWith(u8, topnode.name, "_")) {
            continue;
        }
        top_prefix: {
            if (options.ignore_unknown_prefixes) {
                for (TOP_LEVEL_PREFIXES) |prefix| {
                    if (namespace_equals(topnode.name, prefix)) break :top_prefix;
                }
                continue;
            }
        }

        var child = topnode.child;
        if (topnode.top_level_name) |tln| {
            if (topnode.child) |_| std.debug.panic("Node '{s}' ('{s}') is both declaration and namespace.", .{topnode.name, tln});
            try add_file_level_node(&file_level_names, topnode);
        }

        while(child) |node| : (child = node.next_sibling) {
            if (options.ignore_file_level_underscore_prefix and std.mem.startsWith(u8, node.name, "_")) {
                continue;
            }
            if (options.ignore_file_level_underscore_suffix and std.mem.endsWith(u8, node.name, "_")) {
                continue;
            }

            try add_file_level_node(&file_level_names, node);
        } // child loop
    } // top level loop

    try writer.writeAll("pub const ");
    try writer.writeAll(C_NAMESPACE);
    try writer.writeAll(" = @import(\"");
    try writer.writeAll(C_NAMESPACE);
    try writer.writeAll("\");\n");

    // iterate to write output, ignoring any duplicate file-level names
    for (file_level_names.values()) |file_level_node| {
        if (file_level_node == &DUPLICATE_ENTRY_REMOVED) continue;
        try file_level_node.write_code(writer, 0);
    }

    // don't forget
    try writer.flush();
}
