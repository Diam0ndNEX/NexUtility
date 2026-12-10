// swift-tools-version: 6.0
// NexArchive: the Archives group and the Files tab of NexUtility.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md). They are vendored
// as source under Sources/C* (see vendor/update.sh for versions and licenses) and wrapped by CNexArc, a small
// C layer with its own tests (CTests/, run with `make -C Packages/NexArchive/CTests test` on Linux or macOS).
import PackageDescription

let lzmaDirs = ["common", "check", "lz", "lzma", "rangecoder", "delta", "simple", "tuklib"]

// UnRAR: the files of its makefile's library build (the other .cpp files are #included by these).
let unrarFiles = ["rar", "strlist", "strfn", "pathfn", "smallfn", "global", "file", "filefn", "filcreat", "archive",
                  "arcread", "unicode", "system", "crypt", "crc", "rawread", "encname", "resource", "match", "timefn",
                  "rdwrfn", "consio", "options", "errhnd", "rarvm", "secpassword", "rijndael", "getbits", "sha1",
                  "sha256", "blake2s", "hash", "extinfo", "extract", "volume", "list", "find", "unpack", "headers",
                  "threadpool", "rs16", "cmddata", "ui", "largepage", "filestr", "scantree", "dll", "qopen",
                  "nex_unrar"].map { "src/\($0).cpp" }

// libarchive's disk layer isn't used: nexarc writes every file itself (path checks), and leaving it out keeps
// the platform-specific ACL/xattr/fflags code out of the build. Same list as CTests/Makefile.
let archiveExcluded = ["archive_read_disk_entry_from_file.c", "archive_read_disk_posix.c",
                       "archive_read_disk_set_standard_lookup.c", "archive_write_disk_posix.c",
                       "archive_write_disk_set_standard_lookup.c", "archive_read_extract.c", "archive_read_extract2.c",
                       "LICENSE"]

let package = Package(
    name: "NexArchive",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexArchive", targets: ["NexArchive"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(
            name: "CZstd",
            path: "Sources/CZstd",
            exclude: ["LICENSE"],
            sources: ["common", "compress", "decompress"],
            cSettings: [.define("ZSTD_DISABLE_ASM", to: "1"), .define("ZSTD_MULTITHREAD", to: "1")]
        ),
        .target(
            name: "CLz4",
            path: "Sources/CLz4",
            exclude: ["LICENSE"],
            sources: ["lz4.c", "lz4hc.c", "lz4frame.c", "xxhash.c"],
            cSettings: [.define("XXH_NAMESPACE", to: "LZ4_")]
        ),
        .target(
            name: "CLzma",
            path: "Sources/CLzma",
            exclude: ["LICENSE", "check/crc32_x86.S", "check/crc64_x86.S"],
            sources: lzmaDirs,
            cSettings: [.define("HAVE_CONFIG_H"), .define("LZMA_API_STATIC"), .headerSearchPath(".")]
                + lzmaDirs.map { .headerSearchPath($0) }
        ),
        .target(
            name: "CArchive",
            dependencies: ["CZstd", "CLz4", "CLzma"],
            path: "Sources/CArchive",
            exclude: archiveExcluded,
            cSettings: [.define("HAVE_CONFIG_H"), .define("LZMA_API_STATIC"), .headerSearchPath(".")],
            linkerSettings: [.linkedLibrary("z"), .linkedLibrary("bz2"), .linkedLibrary("iconv")]
        ),
        .target(
            name: "CPLzma",
            path: "Sources/CPLzma",
            exclude: ["LICENSE"],
            sources: ["src"],
            cSettings: [.define("LIBPLZMA_VERSION_BUILD", to: "1464")],
            cxxSettings: [.define("LIBPLZMA_VERSION_BUILD", to: "1464")]
        ),
        .target(
            name: "CUnrar",
            path: "Sources/CUnrar",
            exclude: ["LICENSE.txt"],
            sources: unrarFiles,
            cxxSettings: [.define("RARDLL"), .define("SILENT"), .define("RAR_SMP"),
                          .define("_FILE_OFFSET_BITS", to: "64"), .define("_LARGEFILE_SOURCE")]
        ),
        .target(name: "CNexArc", dependencies: ["CArchive", "CPLzma", "CUnrar"], path: "Sources/CNexArc"),
        .target(name: "NexArchive", dependencies: ["CNexArc", "NexCore", "NexUI"]),
        .testTarget(name: "NexArchiveTests", dependencies: ["NexArchive"]),
    ],
    swiftLanguageModes: [.v5],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx11
)
