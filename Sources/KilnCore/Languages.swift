import Foundation

public enum TokenKind: UInt8, CaseIterable {
    case comment, string, number, constant, keyword, storage, type, call, name
    case tag, attribute, op, variable, selfVar, key, jsonKey, plainScalar, heading
    case inserted, deleted, changed, meta
}

public struct Token {
    public var start: Int
    public var length: Int
    public var kind: TokenKind
    public init(_ start: Int, _ length: Int, _ kind: TokenKind) { self.start = start; self.length = length; self.kind = kind }
}

public final class Language {
    public enum Mode { case plain, generic, markup, yaml, json, markdown, diff, css }

    public let name: String
    public var mode: Mode = .generic
    public var extensions: [String] = []
    public var filenames: [String] = []
    public var shebangs: [String] = []
    public var lineComments: [String] = [] { didSet { lineCommentsU = lineComments.map { Array($0.utf16) } } }
    public var block: (String, String)? { didSet { blockU = block.map { (Array($0.0.utf16), Array($0.1.utf16)) } } }
    /// (open, close, multiline)
    public var strings: [(String, String, Bool)] = [] {
        didSet { stringsU = strings.map { (Array($0.0.utf16), Array($0.1.utf16), $0.2) } }
    }
    public var keywords: Set<String> = []
    public var storage: Set<String> = []
    public var constants: Set<String> = []
    public var selfWords: Set<String> = []
    public var builtins: Set<String> = []
    public var defWords: Set<String> = []
    public var caseInsensitive = false
    public var capsTypes = false
    public var decorators = false
    public var dollarVars = false
    public var preprocessor = false
    public var rustChars = false
    public var colonIndent = false
    public var hashNeedsSpace = false
    public var extraIdent: Set<UInt16> = []

    var lineCommentsU: [[UInt16]] = []
    var blockU: ([UInt16], [UInt16])?
    var stringsU: [([UInt16], [UInt16], Bool)] = []

    init(_ name: String, _ ext: String = "", _ configure: (Language) -> Void = { _ in }) {
        self.name = name
        self.extensions = ext.split(separator: " ").map(String.init)
        configure(self)
    }
}

private func w(_ s: String) -> Set<String> { Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)) }
private let dq: (String, String, Bool) = ("\"", "\"", false)
private let sq: (String, String, Bool) = ("'", "'", false)
private let bt: (String, String, Bool) = ("`", "`", true)

public enum Languages {
    public static let plain = Language("Plain Text", "txt") { $0.mode = .plain }

    static let cLike: (Language) -> Void = {
        $0.lineComments = ["//"]; $0.block = ("/*", "*/"); $0.strings = [dq, sq]
    }

    public static let javascript = Language("JavaScript", "js mjs cjs jsx") {
        cLike($0); $0.strings = [dq, sq, bt]
        $0.keywords = w("break case catch continue debugger default delete do else export extends finally for from if import in instanceof new of return switch throw try typeof void while with yield await async static get set as")
        $0.storage = w("var let const function class")
        $0.constants = w("true false null undefined NaN Infinity")
        $0.selfWords = w("this super arguments")
        $0.builtins = w("console require module exports window document Math JSON Object Array String Number Boolean Promise Map Set Symbol Error Date RegExp parseInt parseFloat setTimeout setInterval fetch")
        $0.defWords = w("function class")
        $0.extraIdent = [36]
        $0.shebangs = ["node"]
    }

    public static let css = Language("CSS", "css scss less") { $0.mode = .css; $0.block = ("/*", "*/") }

    static let jinja = Language("Jinja") {
        $0.strings = [dq, sq]
        $0.keywords = w("if elif else endif for in endfor block endblock extends include import from as set endset macro endmacro call endcall filter endfilter with endwith not and or is do raw endraw load url csrf_token static trans endtrans comment endcomment autoescape endautoescape empty ifequal endifequal")
        $0.constants = w("true false none True False None")
    }

    public static let all: [Language] = [
        plain,
        Language("Python", "py pyi pyw") {
            $0.lineComments = ["#"]
            $0.strings = [("\"\"\"", "\"\"\"", true), ("'''", "'''", true), dq, sq]
            $0.keywords = w("and as assert async await break continue del elif else except finally for from if import in is lambda not or pass raise return try while with yield match case global nonlocal")
            $0.storage = w("def class")
            $0.constants = w("True False None NotImplemented Ellipsis __name__ __file__ __doc__")
            $0.selfWords = w("self cls")
            $0.builtins = w("print len range int str float list dict set tuple bool bytes open isinstance issubclass super type enumerate zip map filter sorted reversed sum min max abs any all repr getattr setattr hasattr delattr input iter next id object format round divmod callable vars dir hash staticmethod classmethod property Exception ValueError TypeError KeyError IndexError RuntimeError AttributeError OSError IOError StopIteration NotImplementedError ImportError FileNotFoundError")
            $0.defWords = w("def class")
            $0.decorators = true; $0.colonIndent = true
            $0.filenames = ["SConstruct", "Snakefile"]; $0.shebangs = ["python"]
        },
        Language("Rust", "rs") {
            cLike($0); $0.strings = [("\"", "\"", true), sq]; $0.rustChars = true
            $0.keywords = w("as break continue else for if in loop match return while where unsafe use mod pub crate extern move ref dyn async await mut super")
            $0.storage = w("fn let const static struct enum trait type impl union i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str")
            $0.constants = w("true false None Some Ok Err")
            $0.selfWords = w("self Self")
            $0.defWords = w("fn struct enum trait type mod union")
            $0.capsTypes = true
        },
        Language("Swift", "swift") {
            cLike($0); $0.strings = [("\"\"\"", "\"\"\"", true), dq]
            $0.keywords = w("if else guard for in while repeat switch case default break continue return throw throws try catch do defer import as is where async await inout rethrows some any public private fileprivate internal open static final override mutating nonmutating lazy weak unowned indirect convenience required fallthrough get set willSet didSet")
            $0.storage = w("func let var class struct enum protocol extension typealias init deinit subscript actor associatedtype operator")
            $0.constants = w("true false nil")
            $0.selfWords = w("self Self super")
            $0.defWords = w("func class struct enum protocol extension typealias actor")
            $0.decorators = true; $0.capsTypes = true
        },
        Language("C", "c h") {
            cLike($0); $0.preprocessor = true
            $0.keywords = w("if else for while do switch case default break continue return goto sizeof typedef extern static const volatile inline register restrict")
            $0.storage = w("int char float double void long short unsigned signed bool size_t ssize_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t struct union enum auto")
            $0.constants = w("NULL true false")
            $0.defWords = w("struct union enum")
        },
        Language("C++", "cpp cc cxx hpp hh hxx mm m") {
            cLike($0); $0.preprocessor = true
            $0.keywords = w("if else for while do switch case default break continue return goto sizeof typedef extern static const volatile inline register new delete try catch throw using namespace template typename public private protected virtual override final constexpr noexcept friend explicit operator mutable static_cast dynamic_cast reinterpret_cast const_cast co_await co_return co_yield")
            $0.storage = w("int char float double void long short unsigned signed bool size_t auto struct union enum class wchar_t")
            $0.constants = w("NULL nullptr true false")
            $0.selfWords = w("this")
            $0.defWords = w("struct union enum class namespace")
        },
        Language("C#", "cs csx") {
            cLike($0); $0.preprocessor = true
            $0.strings = [("\"\"\"", "\"\"\"", true), ("@\"", "\"", true), dq, sq]
            $0.keywords = w("if else for foreach in while do switch case default break continue return goto throw try catch finally using namespace new is as public private protected internal static readonly const sealed abstract virtual override async await yield lock checked unchecked unsafe fixed ref out params partial where get set init add remove when typeof sizeof nameof operator implicit explicit extern volatile event")
            $0.storage = w("class struct interface enum record delegate var void int uint long ulong short ushort byte sbyte char string bool float double decimal object dynamic nint nuint")
            $0.constants = w("true false null")
            $0.selfWords = w("this base")
            $0.defWords = w("class struct interface enum record namespace")
            $0.capsTypes = true
        },
        Language("Java", "java") {
            cLike($0); $0.decorators = true; $0.capsTypes = true
            $0.strings = [("\"\"\"", "\"\"\"", true), dq, sq]
            $0.keywords = w("if else for while do switch case default break continue return throw throws try catch finally import package new instanceof public private protected static final abstract synchronized volatile transient native strictfp extends implements assert yield permits sealed")
            $0.storage = w("class interface enum record var void int long short byte char boolean float double")
            $0.constants = w("true false null")
            $0.selfWords = w("this super")
            $0.defWords = w("class interface enum record")
        },
        Language("Kotlin", "kt kts") {
            cLike($0); $0.decorators = true; $0.capsTypes = true
            $0.strings = [("\"\"\"", "\"\"\"", true), dq, sq]
            $0.keywords = w("if else for while do when break continue return throw try catch finally import package as is in out public private protected internal open final abstract override suspend inline data sealed companion lateinit by where")
            $0.storage = w("fun val var class interface object enum typealias constructor init")
            $0.constants = w("true false null")
            $0.selfWords = w("this super it")
            $0.defWords = w("fun class interface object typealias")
        },
        Language("Go", "go") {
            cLike($0); $0.strings = [dq, sq, bt]
            $0.keywords = w("break case chan continue default defer else fallthrough for go goto if import package range return select switch")
            $0.storage = w("func var const type struct interface map string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 bool byte rune error any")
            $0.constants = w("true false nil iota")
            $0.builtins = w("append cap close complex copy delete imag len make new panic print println real recover min max clear")
            $0.defWords = w("func type")
        },
        javascript,
        Language("TypeScript", "ts tsx mts cts") {
            cLike($0); $0.strings = [dq, sq, bt]; $0.decorators = true; $0.capsTypes = true
            $0.keywords = javascript.keywords.union(w("implements declare namespace abstract readonly public private protected keyof infer is satisfies override"))
            $0.storage = w("var let const function class interface type enum string number boolean any unknown never void object")
            $0.constants = javascript.constants
            $0.selfWords = javascript.selfWords
            $0.builtins = javascript.builtins
            $0.defWords = w("function class interface type enum")
            $0.extraIdent = [36]
        },
        Language("Ruby", "rb rake gemspec") {
            $0.lineComments = ["#"]; $0.strings = [dq, sq, bt]
            $0.keywords = w("alias and begin break case do else elsif end ensure for if in next not or redo rescue retry return then unless until when while yield require require_relative include extend attr_reader attr_writer attr_accessor private public protected raise")
            $0.storage = w("def class module")
            $0.constants = w("true false nil")
            $0.selfWords = w("self super")
            $0.defWords = w("def class module")
            $0.filenames = ["Gemfile", "Rakefile", "Vagrantfile", "Brewfile"]; $0.shebangs = ["ruby"]
        },
        Language("Shell Script", "sh bash zsh fish ksh") {
            $0.lineComments = ["#"]; $0.hashNeedsSpace = true; $0.dollarVars = true
            $0.strings = [("\"", "\"", true), ("'", "'", true)]
            $0.keywords = w("if then else elif fi for while until do done case esac in function select return exit break continue local export readonly declare typeset unset shift source alias set trap eval exec")
            $0.builtins = w("echo printf cd pwd read test ls cat grep sed awk find xargs mkdir rm cp mv touch chmod chown curl wget tar git make sudo kill sleep wait true false")
            $0.extraIdent = [45]
            $0.filenames = [".bashrc", ".zshrc", ".profile", ".bash_profile", ".zprofile", ".zshenv"]
            $0.shebangs = ["sh", "bash", "zsh"]
        },
        Language("SQL", "sql") {
            $0.lineComments = ["--"]; $0.block = ("/*", "*/"); $0.strings = [sq, dq]; $0.caseInsensitive = true
            $0.keywords = w("select from where and or not in is null like between join inner left right outer full cross on as group by order having limit offset union all distinct insert into values update set delete create alter drop table index view database schema primary key foreign references constraint default unique check if exists case when then else end begin commit rollback transaction with returning asc desc grant revoke truncate")
            $0.storage = w("int integer bigint smallint serial text varchar char boolean bool date timestamp timestamptz time numeric decimal real float double json jsonb uuid blob")
            $0.constants = w("true false")
            $0.builtins = w("count sum avg min max coalesce nullif now lower upper length substr substring trim cast round")
        },
        Language("Lua", "lua") {
            $0.lineComments = ["--"]; $0.block = ("--[[", "]]"); $0.strings = [dq, sq, ("[[", "]]", true)]
            $0.keywords = w("and break do else elseif end for goto if in not or repeat return then until while")
            $0.storage = w("function local")
            $0.constants = w("true false nil")
            $0.selfWords = w("self")
            $0.defWords = w("function")
        },
        Language("PHP", "php") {
            cLike($0); $0.lineComments = ["//", "#"]; $0.dollarVars = true
            $0.keywords = w("if else elseif endif for foreach endforeach while endwhile do switch case default break continue return throw try catch finally use namespace new instanceof public private protected static final abstract extends implements echo print require require_once include include_once as global yield match fn")
            $0.storage = w("function class interface trait enum var const array string int float bool void mixed")
            $0.constants = w("true false null TRUE FALSE NULL")
            $0.selfWords = w("this self parent")
            $0.defWords = w("function class interface trait enum")
        },
        Language("TOML", "toml") {
            $0.lineComments = ["#"]
            $0.strings = [("\"\"\"", "\"\"\"", true), ("'''", "'''", true), dq, sq]
            $0.constants = w("true false")
            $0.extraIdent = [45]
            $0.filenames = ["Cargo.lock", "Pipfile"]
        },
        Language("INI", "ini cfg conf properties editorconfig") {
            $0.lineComments = [";", "#"]; $0.strings = [dq, sq]
            $0.constants = w("true false yes no on off")
            $0.filenames = [".gitconfig", ".npmrc"]
        },
        Language("Dockerfile", "dockerfile") {
            $0.lineComments = ["#"]; $0.strings = [dq, sq]; $0.dollarVars = true
            $0.keywords = w("FROM RUN CMD LABEL MAINTAINER EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS")
            $0.filenames = ["Dockerfile", "Containerfile"]
        },
        Language("Makefile", "mk mak") {
            $0.lineComments = ["#"]; $0.strings = [dq, sq]; $0.dollarVars = true
            $0.keywords = w("ifeq ifneq ifdef ifndef else endif include define endef export unexport override vpath")
            $0.filenames = ["Makefile", "makefile", "GNUmakefile"]
        },
        Language("HTML", "html htm xhtml vue svelte") { $0.mode = .markup; $0.block = ("<!--", "-->") },
        Language("XML", "xml xsd xsl xslt svg plist tmTheme csproj props targets xaml") { $0.mode = .markup; $0.block = ("<!--", "-->") },
        css,
        Language("YAML", "yaml yml") { $0.mode = .yaml; $0.lineComments = ["#"]; $0.colonIndent = true },
        Language("JSON", "json jsonc json5 sublime-settings sublime-keymap sublime-project sublime-commands ipynb") {
            $0.mode = .json; $0.lineComments = ["//"]; $0.block = ("/*", "*/")
            $0.filenames = [".prettierrc", ".eslintrc", ".babelrc"]
        },
        Language("Markdown", "md markdown mdx") { $0.mode = .markdown; $0.block = ("<!--", "-->") },
        Language("Diff", "diff patch") { $0.mode = .diff },
    ]

    public static func named(_ name: String) -> Language? {
        all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Picks a language from the file name, user extension overrides, then the first line.
    public static func detect(filename: String, firstLine: String = "", overrides: [String: String] = [:]) -> Language {
        let base = (filename as NSString).lastPathComponent
        let ext = (base as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let n = overrides[ext], let l = named(n) { return l }
        if let l = all.first(where: { $0.filenames.contains(base) }) { return l }
        if !ext.isEmpty, let l = all.first(where: { $0.extensions.contains(ext) }) { return l }
        if base.hasPrefix("Dockerfile") { return named("Dockerfile")! }
        if firstLine.hasPrefix("#!") {
            let words = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "/" }).map(String.init)
            for word in words.reversed() {
                if let l = all.first(where: { lang in lang.shebangs.contains(where: { word == $0 || (word.hasPrefix($0) && $0.count > 2) }) }) { return l }
            }
        }
        if firstLine.hasPrefix("<?xml") { return named("XML")! }
        return plain
    }
}
