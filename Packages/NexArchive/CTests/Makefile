# Local (Linux/macOS) build of the C archive engine with the same file lists and defines as Package.swift,
# plus a C test program. CI does not use this; it lets the engine be tested without Xcode.
#   make -C Packages/NexArchive/CTests test
S := ../Sources
B := $(or $(BUILD),/tmp/nexarc-build)
CC ?= cc
CXX ?= c++
OPT := -O1 -g -fPIC -w

ZSTD_SRC := $(wildcard $(S)/CZstd/common/*.c $(S)/CZstd/compress/*.c $(S)/CZstd/decompress/*.c)
ZSTD_FLAGS := -DZSTD_DISABLE_ASM=1 -DZSTD_MULTITHREAD=1 -I$(S)/CZstd/include
LZ4_SRC := $(S)/CLz4/lz4.c $(S)/CLz4/lz4hc.c $(S)/CLz4/lz4frame.c $(S)/CLz4/xxhash.c
LZ4_FLAGS := -DXXH_NAMESPACE=LZ4_ -I$(S)/CLz4/include
LZMA_DIRS := common check lz lzma rangecoder delta simple tuklib
LZMA_SRC := $(wildcard $(foreach d,$(LZMA_DIRS),$(S)/CLzma/$(d)/*.c))
LZMA_FLAGS := -DHAVE_CONFIG_H -DLZMA_API_STATIC -I$(S)/CLzma -I$(S)/CLzma/include $(foreach d,$(LZMA_DIRS),-I$(S)/CLzma/$(d))
# Disk read/write and extract-to-disk aren't used (nexarc writes files itself); leaving them out keeps the
# platform-specific code (ACLs, xattrs, fflags) out of the build. Same list as Package.swift.
ARCHIVE_EXCLUDE := archive_read_disk_entry_from_file archive_read_disk_posix archive_read_disk_set_standard_lookup \
  archive_write_disk_posix archive_write_disk_set_standard_lookup archive_read_extract archive_read_extract2
ARCHIVE_SRC := $(filter-out $(addprefix $(S)/CArchive/,$(addsuffix .c,$(ARCHIVE_EXCLUDE))),$(wildcard $(S)/CArchive/*.c))
ARCHIVE_FLAGS := -DHAVE_CONFIG_H -DLZMA_API_STATIC -I$(S)/CArchive -I$(S)/CArchive/include -I$(S)/CZstd/include -I$(S)/CLz4/include -I$(S)/CLzma/include
PLZMA_SRC := $(shell find $(S)/CPLzma -name '*.c' -o -name '*.cpp')
PLZMA_FLAGS := -DLIBPLZMA_VERSION_BUILD=1464 -I$(S)/CPLzma/include
UNRAR_FILES := rar strlist strfn pathfn smallfn global file filefn filcreat archive arcread unicode system crypt crc \
  rawread encname resource match timefn rdwrfn consio options errhnd rarvm secpassword rijndael getbits sha1 sha256 \
  blake2s hash extinfo extract volume list find unpack headers threadpool rs16 cmddata ui largepage \
  filestr scantree dll qopen nex_unrar
UNRAR_SRC := $(addprefix $(S)/CUnrar/src/,$(addsuffix .cpp,$(UNRAR_FILES)))
UNRAR_FLAGS := -DRARDLL -DSILENT -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -DRAR_SMP -I$(S)/CUnrar/include
NEXARC_SRC := $(wildcard $(S)/CNexArc/*.c)
NEXARC_FLAGS := -I$(S)/CNexArc/include -I$(S)/CArchive/include -I$(S)/CPLzma/include -I$(S)/CUnrar/include -Wall -Wextra -Wno-unused-parameter

obj = $(patsubst $(S)/%,$(B)/%.o,$(1))
$(B)/CZstd/%.o: $(S)/CZstd/% ; @mkdir -p $(dir $@); $(CC) $(OPT) $(ZSTD_FLAGS) -c $< -o $@
$(B)/CLz4/%.o: $(S)/CLz4/% ; @mkdir -p $(dir $@); $(CC) $(OPT) $(LZ4_FLAGS) -c $< -o $@
$(B)/CLzma/%.o: $(S)/CLzma/% ; @mkdir -p $(dir $@); $(CC) $(OPT) $(LZMA_FLAGS) -c $< -o $@
$(B)/CArchive/%.o: $(S)/CArchive/% ; @mkdir -p $(dir $@); $(CC) $(OPT) $(ARCHIVE_FLAGS) -c $< -o $@
$(B)/CPLzma/%.c.o: $(S)/CPLzma/%.c ; @mkdir -p $(dir $@); $(CC) $(OPT) $(PLZMA_FLAGS) -c $< -o $@
$(B)/CPLzma/%.cpp.o: $(S)/CPLzma/%.cpp ; @mkdir -p $(dir $@); $(CXX) $(OPT) -std=c++11 $(PLZMA_FLAGS) -c $< -o $@
$(B)/CUnrar/%.o: $(S)/CUnrar/% ; @mkdir -p $(dir $@); $(CXX) $(OPT) -std=c++11 $(UNRAR_FLAGS) -c $< -o $@
$(B)/CNexArc/%.o: $(S)/CNexArc/% ; @mkdir -p $(dir $@); $(CC) -O1 -g -fPIC $(NEXARC_FLAGS) -c $< -o $@

OBJS := $(call obj,$(ZSTD_SRC) $(LZ4_SRC) $(LZMA_SRC) $(ARCHIVE_SRC) $(PLZMA_SRC) $(UNRAR_SRC) $(NEXARC_SRC))

$(B)/libnexarc.a: $(OBJS) ; @rm -f $@; ar rcs $@ $(OBJS)

$(B)/nexarc_test: ctest.c $(B)/libnexarc.a
	$(CC) -g -c -I$(S)/CNexArc/include ctest.c -o $(B)/ctest.o && $(CXX) -g $(B)/ctest.o $(B)/libnexarc.a -lz -lbz2 -lcrypto -lpthread -o $@

test: $(B)/nexarc_test
	python3 make_fixtures.py $(B)/gen
	cd $(CURDIR) && $(B)/nexarc_test fixtures $(B)/gen

.PHONY: test

# Links every object directly (as Xcode does with SPM targets) to catch undefined symbols in unused files.
linkcheck: $(OBJS) $(B)/nexarc_test
	@$(CXX) $(B)/ctest.o $(OBJS) -lz -lbz2 -lcrypto -lpthread -o $(B)/linkcheck && echo "link check ok"
.PHONY: linkcheck
