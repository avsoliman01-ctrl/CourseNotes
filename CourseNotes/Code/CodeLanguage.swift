import Foundation

/// How a language marks its blocks. Decides how recognized code is repaired and indented.
enum CodeBlockStyle {
    /// `{ … }`: C, C++, C#, Java, JavaScript, Swift, Rust, Go.
    case braces
    /// Indentation and a trailing colon: Python.
    case indentation
    /// `begin … end`, `module … endmodule`: Verilog and SystemVerilog.
    case beginEnd
    /// Keyword blocks kept with the handwritten indentation: VHDL, MATLAB.
    case keywords
    /// Labels, mnemonics, operands and comments in columns.
    case assembly
    case plain
}

/// Languages a code box can be written in.
enum CodeLanguage: String, Codable, CaseIterable, Identifiable {
    case c, cpp, csharp, java, javascript, python, swift, rust, go, matlab
    case avrAssembly, armAssembly, vhdl, verilog, systemVerilog, plainText

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .java: "Java"
        case .javascript: "JavaScript"
        case .python: "Python"
        case .swift: "Swift"
        case .rust: "Rust"
        case .go: "Go"
        case .matlab: "MATLAB"
        case .avrAssembly: "AVR Assembly"
        case .armAssembly: "ARM Assembly"
        case .vhdl: "VHDL"
        case .verilog: "Verilog"
        case .systemVerilog: "SystemVerilog"
        case .plainText: "Plain Text"
        }
    }

    var blockStyle: CodeBlockStyle {
        switch self {
        case .c, .cpp, .csharp, .java, .javascript, .swift, .rust, .go: .braces
        case .python: .indentation
        case .verilog, .systemVerilog: .beginEnd
        case .vhdl, .matlab: .keywords
        case .avrAssembly, .armAssembly: .assembly
        case .plainText: .plain
        }
    }

    /// Blocks always need braces (no single-statement `if` without them).
    var requiresBraces: Bool {
        self == .swift || self == .rust || self == .go
    }

    /// VHDL and assembly ignore case; keywords are matched and corrected without it.
    var isCaseSensitive: Bool {
        switch self {
        case .vhdl, .avrAssembly, .armAssembly: false
        default: true
        }
    }

    var lineComments: [String] {
        switch self {
        case .python: ["#"]
        case .matlab: ["%"]
        case .vhdl: ["--"]
        case .avrAssembly: [";", "//"]
        case .armAssembly: ["@", "//", ";"]
        case .plainText: []
        default: ["//"]
        }
    }

    var blockComment: (open: String, close: String)? {
        switch self {
        case .python, .matlab, .vhdl, .armAssembly, .plainText: nil
        default: ("/*", "*/")
        }
    }

    /// Characters that open string literals.
    var stringDelimiters: [Character] {
        switch self {
        // Verilog's ' is a number base, VHDL's an attribute or character, Rust's a lifetime.
        case .verilog, .systemVerilog, .vhdl, .rust: ["\""]
        case .javascript: ["\"", "'", "`"]
        case .plainText: []
        default: ["\"", "'"]
        }
    }

    /// A word starting with this character is a preprocessor directive or assembler directive.
    var directivePrefix: Character? {
        switch self {
        case .c, .cpp, .csharp: "#"
        case .verilog, .systemVerilog: "`"
        case .avrAssembly, .armAssembly: "."
        default: nil
        }
    }

    var keywords: Set<String> { CodeVocabulary.keywords[self] ?? [] }
    var types: Set<String> { CodeVocabulary.types[self] ?? [] }
    var directives: Set<String> { CodeVocabulary.directives[self] ?? [] }
}

/// Keywords, types and directives per language. Keywords drive syntax coloring and the
/// correction of misread letters (`whiIe` → `while`); types and registers are colored separately.
enum CodeVocabulary {
    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static let cKeywords = """
        auto break case const continue default do else enum extern for goto if inline register \
        restrict return sizeof static struct switch typedef union volatile while true false NULL
        """
    private static let cTypes = """
        int char float double void long short unsigned signed bool _Bool size_t FILE \
        uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t
        """
    private static let cppKeywords = cKeywords + """
         alignas alignof and asm catch class concept constexpr consteval const_cast decltype delete \
        dynamic_cast explicit export friend mutable namespace new noexcept not nullptr operator or private \
        protected public reinterpret_cast requires static_assert static_cast template this throw try \
        typeid typename using virtual override final
        """
    private static let assemblyAVR = """
        add adc adiw sub subi sbc sbci sbiw and andi or ori eor com neg sbr cbr inc dec tst clr ser \
        mul muls mulsu fmul fmuls fmulsu rjmp ijmp eijmp jmp rcall icall eicall call ret reti cpse cp cpc \
        cpi sbrc sbrs sbic sbis brbs brbc breq brne brcs brcc brsh brlo brmi brpl brge brlt brhs brhc \
        brts brtc brvs brvc brie brid mov movw ldi ld ldd lds st std sts lpm elpm spm in out push pop xch \
        las lac lat lsl lsr rol ror asr swap bset bclr sbi cbi bst bld sec clc sen cln sez clz sei cli ses \
        cls sev clv set clt seh clh break nop sleep wdr des
        """
    private static let assemblyARM = """
        mov movs mvn mvns add adds adc adcs sub subs sbc sbcs rsb rsbs mul muls mla mls umull smull sdiv \
        udiv and ands orr orrs eor eors bic bics lsl lsls lsr lsrs asr asrs ror rors cmp cmn tst teq b bl \
        bx blx beq bne bgt blt bge ble bhi bls bhs blo bcs bcc bmi bpl bvs bvc ldr ldrb ldrh ldrsb ldrsh \
        str strb strh ldm ldmia stm stmia stmdb push pop nop svc swi cbz cbnz it ite itt movw movt adr \
        wfi wfe
        """
    private static let verilogKeywords = """
        always and assign automatic begin buf bufif0 bufif1 case casex casez default defparam disable \
        edge else end endcase endfunction endgenerate endmodule endprimitive endspecify endtable endtask \
        event for force forever fork function generate highz0 highz1 if ifnone initial join large \
        localparam macromodule medium module nand negedge nmos nor not notif0 notif1 or parameter pmos \
        posedge primitive pull0 pull1 pulldown pullup release repeat scalared small specify specparam \
        strong0 strong1 table task tran tranif0 tranif1 vectored wait weak0 weak1 while xnor xor
        """
    private static let verilogTypes = """
        wire reg integer real realtime time tri tri0 tri1 triand trior trireg wand wor supply0 supply1 \
        input output inout signed unsigned genvar
        """

    static let keywords: [CodeLanguage: Set<String>] = [
        .c: words(cKeywords),
        .cpp: words(cppKeywords),
        .csharp: words("""
            abstract as base break case catch checked class const continue default delegate do else enum \
            event explicit extern false finally fixed for foreach goto if implicit in interface internal is \
            lock namespace new null operator out override params private protected public readonly ref \
            return sealed sizeof stackalloc static struct switch this throw true try typeof unchecked \
            unsafe using virtual volatile while async await get set value yield record init var
            """),
        .java: words("""
            abstract assert break case catch class const continue default do else enum extends final \
            finally for goto if implements import instanceof interface native new package private \
            protected public return static strictfp super switch synchronized this throw throws transient \
            try volatile while true false null var record
            """),
        .javascript: words("""
            break case catch class const continue debugger default delete do else export extends finally \
            for function if import in instanceof let new return super switch this throw try typeof var \
            void while with yield async await of true false null undefined static get set
            """),
        .python: words("""
            False None True and as assert async await break class continue def del elif else except \
            finally for from global if import in is lambda nonlocal not or pass raise return try while \
            with yield match case
            """),
        .swift: words("""
            associatedtype class deinit enum extension fileprivate func import init inout internal let \
            open operator private protocol public rethrows static struct subscript typealias var break \
            case continue default defer do else fallthrough for guard if in repeat return switch where \
            while as catch false is nil self Self super throw throws true try async await some any \
            mutating override final lazy weak
            """),
        .rust: words("""
            as async await break const continue crate dyn else enum extern false fn for if impl in let \
            loop match mod move mut pub ref return self Self static struct super trait true type unsafe \
            use where while
            """),
        .go: words("""
            break case chan const continue default defer else fallthrough for func go goto if import \
            interface map package range return select struct switch type var true false nil iota
            """),
        .matlab: words("""
            break case catch classdef continue else elseif end for function global if otherwise parfor \
            persistent return spmd switch try while true false
            """),
        .avrAssembly: words(assemblyAVR),
        .armAssembly: words(assemblyARM),
        .vhdl: words("""
            abs access after alias all and architecture array assert attribute begin block body buffer \
            bus case component configuration constant disconnect downto else elsif end entity exit file \
            for function generate generic group guarded if impure in inertial inout is label library \
            linkage literal loop map mod nand new next nor not null of on open or others out package port \
            postponed procedure process pure range record register reject rem report return rol ror \
            select severity signal shared sla sll sra srl subtype then to transport type unaffected units \
            until use variable wait when while with xnor xor
            """),
        .verilog: words(verilogKeywords),
        .systemVerilog: words(verilogKeywords + """
             always_comb always_ff always_latch assert assume break class const constraint continue cover \
            covergroup coverpoint do endclass endclocking endgroup endinterface endpackage endprogram \
            endproperty endsequence enum export extends extern final foreach iff import inside interface \
            join_any join_none local modport new null package packed priority program property protected \
            pure rand randc return sequence solve static struct super this typedef union unique virtual \
            void with
            """),
    ]

    static let types: [CodeLanguage: Set<String>] = [
        .c: words(cTypes),
        .cpp: words(cTypes + " string vector map set array unique_ptr shared_ptr std auto wchar_t cout cin endl"),
        .csharp: words("bool byte char decimal double float int long object sbyte short string uint ulong ushort void List Dictionary Console Math String"),
        .java: words("boolean byte char double float int long short void String Integer Double List ArrayList Map HashMap System Object Math Scanner"),
        .javascript: words("console Math Array Object String Number Boolean Promise JSON document window Map Set Date"),
        .python: words("print len range int float str list dict set tuple bool input open self enumerate zip map filter sum min max abs sorted type isinstance super object Exception ValueError"),
        .swift: words("Int Double Float String Bool Character Array Dictionary Set Void Optional UInt8 UInt16 UInt32 Int32 Int64 print"),
        .rust: words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Some None Result Ok Err Box println"),
        .go: words("bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr fmt make len append cap new panic"),
        .matlab: words("disp fprintf zeros ones size length plot figure linspace sum mean max min abs sqrt sin cos exp pi eye inv numel"),
        .avrAssembly: words((0...31).map { "r\($0)" }.joined(separator: " ")
            + " x y z xl xh yl yh zl zh sreg spl sph ramend low high porta ddra pina portb ddrb pinb portc ddrc pinc portd ddrd pind"),
        .armAssembly: words((0...15).map { "r\($0)" }.joined(separator: " ") + " sp lr pc apsr cpsr"),
        .vhdl: words("std_logic std_logic_vector std_ulogic std_ulogic_vector unsigned signed integer natural positive boolean bit bit_vector real time string character ieee std_logic_1164 numeric_std rising_edge falling_edge to_unsigned to_signed to_integer resize"),
        .verilog: words(verilogTypes),
        .systemVerilog: words(verilogTypes + " logic bit byte int longint shortint string"),
    ]

    /// Preprocessor and assembler directive names, without their prefix.
    static let directives: [CodeLanguage: Set<String>] = [
        .c: words("include define undef ifdef ifndef if elif else endif pragma error"),
        .cpp: words("include define undef ifdef ifndef if elif else endif pragma error"),
        .csharp: words("define undef if elif else endif region endregion pragma nullable"),
        .verilog: words("define include timescale ifdef ifndef else endif undef"),
        .systemVerilog: words("define include timescale ifdef ifndef else endif undef"),
        .avrAssembly: words("include def equ set org cseg dseg eseg db dw dd dq byte macro endmacro endm device list nolist exit if else endif ifdef ifndef error message undef"),
        .armAssembly: words("text data bss global globl section word byte hword asciz ascii align equ set thumb arm syntax end type size"),
    ]
}
