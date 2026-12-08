// REZ3-ASM (.rza) -> C23. C3 0.8.5_1; shared runtime is in include/rza/.
// CLI: rez3asm file.rza [--emit-c | --emit-lib] [-o file.c]
//      rez3asm --lsp
// Ownership invariants use one pass; labels are resolved in a second pass.
// Loading or storing through a dead mediator is a runtime FAULT.
module rez3asm;

import std::io;
import std::io::file;
import std::core::dstring;
import std::core::mem::allocators;
import std::collections::list;
import std::hash::sha256;

const int NODE_MAX            = 16384;
const int PROC_PARAM_MAX      = 64;
const int CELL_MED_MAX        = 64;
const int CASC_MED_MAX        = 64;
const int SOURCE_BYTES_MAX    = 1048576;
const int OUTPUT_BYTES_MAX    = 67108864;
const int CELL_SIZE_BYTES_MAX = 2147483632;
const int WORK_BYTES          = 134217728;
const sz OFFSET_STRING_BYTES  = 96;

char[WORK_BYTES] work_storage;
ArenaAllocator work_arena;
Allocator workmem;
AllocationGuard list_guard;
Allocator list_mem;
ScratchMemory load_offset_scratch;
ScratchMemory store_offset_scratch;

fn void init_workmem() {
	work_arena.init(work_storage[..]);
	workmem = &work_arena;
	load_offset_scratch.init(workmem, OFFSET_STRING_BYTES);
	store_offset_scratch.init(workmem, OFFSET_STRING_BYTES);
	list_guard.init(mem);
	list_mem = &list_guard;
}

// --- model ------------------------------------------------------------------
struct Frame {
	String name;
	int parent; // index in frames, -1 = none
	int first_child;
	int next_sibling;
	int line;
	int name_column;
	bool alive;
	uint gen;
	uint decay_id; // first decay that killed the frame; 0 = alive
	String cname;
	int scope; // 0 = global, otherwise proc index (1-based)
	int res_bytes; // sum of align16(size) over all res
	int outs; // cascade OUT cells in this frame
	int cap;
	bool is_field;
	bool is_procframe; // procedure frame (by value, &f_P_x)
}

enum ScalarType : char {
	NONE,
	U8,
	I8,
	I16,
	U16,
	I32,
	U32,
	I64,
	U64,
	F32,
	F64
}

struct LayoutField {
	String name;
	int name_column;
	ScalarType scalar_type;
	int offset_bytes;
}

struct Layout {
	String name;
	int line;
	int name_column;
	int first_field;
	int field_count;
	int size_bytes;
	int alignment_bytes;
}

struct Cell {
	String name;
	int line;
	int name_column;
	int owner; // current owner after raise
	int home; // frame that owns physical memory
	int size;
	String cname;
	int scope;
	bool async_out;
	int async_site;
	int layout; // -1 = raw bytes
	int element_count; // 0 = raw bytes
	int[CELL_MED_MAX] med_idxs;
	int med_count;
}

struct ViewOperand {
	OperandKind operand_kind;
	int value;
	Immediate immediate;
}

enum MedRootKind : char { CELL, FORMAL }

struct Med {
	String name;
	int line;
	int name_column;
	int cell; // Cell index, -1 for symbolic roots
	MedRootKind root_kind;
	int root; // CELL: cell index; FORMAL: global proc_params index
	int owner; // owner when the mediator was declared
	int issuer; // frame that issued the mediator
	uint gen;
	uint home_gen;
	String cname;
	int scope;
	int view_source; // source mediator, -1 = whole cell
	int cascade; // sync cascade block, -1 = ordinary scope visibility
	bool read_only;
	int extent; // bytes or elements; -1 = dynamic length
	ViewOperand view_offset;
	ViewOperand view_length;
}

enum ProcParamKind : char { VALUE, MEDIATOR }

struct ProcParam {
	String name;
	int line;
	int name_column;
	ProcParamKind kind;
	ValueId value;
	int med;
	int layout;
	bool read_only;
	bool requires_field_root;
}

struct CallArg { ProcParamKind kind; ValueId value; int med; }

struct Proc {
	String name;
	int line;
	int name_column;
	int end_line;
	int frame; // Frame index (procedure frame)
	int block;
	String cname;
	bool called;
	bool contracted;
	int[CASC_MED_MAX] med_idxs;
	bool[CASC_MED_MAX] med_write;
	int med_count;
	int first_param;
	int param_count;
	bool returns_value;
}

struct Cascade {
	String name;
	int line;
	int seq;
	bool is_async;
	int block;
	int scope;
	int[CASC_MED_MAX] med_idxs;
	String[CASC_MED_MAX] med_names;
	int med_count;
	int out_cell; // -1 = none
	int out_frame;
}

struct Block {
	int kind;
	int aux;
	int first_param;
	int param_count;
} // 0 top, 1 proc (aux=idx), 2 casc (aux=seq)

struct LabelDef {
	String name;
	int line;
	int block;
	int param_block;
	bool referenced;
}

enum Op : char {
	CAV,
	RES,
	LAYOUT,
	MED,
	VIEW,
	RAISE,
	DECAY,
	PROBE,
	CASC,
	ENDC,
	LOAD,
	STORE,
	MOV,
	ALU3,
	ALU1,
	CVT,
	BITCAST,
	PRINT,
	LABEL,
	JMP,
	BRZ,
	BRNZ,
	CALL,
	AWAIT,
	RET
}

alias ValueId = int;

struct Instr {
	Op op;
	int line;
	int func; // 0 = main, otherwise proc index (1-based)
	int block;
	ValueId a, b, c; // value ids / imm / off / size / casc idx
	int x, y; // frame/cell/med/proc indices
	String s1;
	Immediate immediate;
	AluOp alu_op;
	OperandKind operand_kind;
	ScalarType scalar_type;
	ScalarType source_type;
}

const int NAME_MAP_MAX = 32768;

struct NameMap {
	String[NAME_MAP_MAX] keys;
	int[NAME_MAP_MAX] values;
	bool[NAME_MAP_MAX] used;
	int count;
}

fn void NameMap.clear(NameMap* map) {
	for (int i = 0; i < NAME_MAP_MAX; i++) map.used[i] = false;
	map.count = 0;
}

fn int? NameMap.get(NameMap* map, String key) {
	usz index = (usz)key.hash() & (NAME_MAP_MAX - 1);
	for (int probes = 0; probes < NAME_MAP_MAX; probes++) {
		if (!map.used[index]) return NOT_FOUND~;
		if (map.keys[index] == key) return map.values[index];
		index = (index + 1) & (NAME_MAP_MAX - 1);
	}
	return NOT_FOUND~;
}

fn bool NameMap.has_key(NameMap* map, String key) {
	return @ok(map.get(key));
}

fn void NameMap.set(NameMap* map, String key, int value) {
	usz index = (usz)key.hash() & (NAME_MAP_MAX - 1);
	for (int probes = 0; probes < NAME_MAP_MAX; probes++) {
		if (map.used[index] && map.keys[index] == key) {
			map.values[index] = value;
			return;
		}
		if (!map.used[index]) {
			assert(map.count < NAME_MAP_MAX);
			map.keys[index] = key;
			map.values[index] = value;
			map.used[index] = true;
			map.count++;
			return;
		}
		index = (index + 1) & (NAME_MAP_MAX - 1);
	}
	unreachable("name map capacity exceeded");
}

// --- global state ---------------------------------------------------------------
List{Frame} frames;
List{Layout} layouts;
List{LayoutField} layout_fields;
List{Cell} cells;
List{Med} meds;
List{Proc} procs;
List{ProcParam} proc_params;
CallArg[NODE_MAX] call_args;
int call_arg_count;
List{Cascade} cascades;
List{Block} blocks;
List{LabelDef} labels;
List{Instr} instrs;
NameMap frame_map;
NameMap layout_map;
NameMap cell_map;
NameMap med_map;
NameMap proc_map;
NameMap label_map;
NameMap label_names;

// Diagnostics for LSP mode (--lsp, src/lsp/server.c3): the same violations
// printed by viol() in CLI, collected in a list instead of stderr
struct Diag {
	int line; // 1-based, same as CLI
	String rule;
	String msg;
}
List{Diag} lsp_diags;
bool g_lsp_mode = false; // --lsp: viol() does not print and the process does not exit
String source_line_raw;

uint gencnt     =  1;
int violations  =  0;
int cur_proc    =  0;    // 0 = top level
int cur_casc    = -1;    // cascade index or -1
int top_ret     =  0;
int casc_seq    =  0;
bool g_lib_mode =  false; // --emit-lib: C23 without main, proc → rza_NAME
char[32] source_hash;

bool g_state_inited = false;
