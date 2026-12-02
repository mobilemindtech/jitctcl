# native/Makefile -- the MIR backend of jitc::tcl: ../lib/libjtmir.so
#
#   make            fetch MIR (pinned commit), build it and the backend
#   make clean      remove the backend's objects and library
#   make distclean  also remove the MIR checkout
#
# Variables: TCLSH (to locate tclConfig.sh), TCLCONFIG, CC, MIR_COMMIT.

TCLSH      ?= tclsh9.0
TCLCONFIG  ?= $(shell echo 'puts [file join [tcl::pkgconfig get libdir,runtime] tclConfig.sh]' | $(TCLSH))
MIR_REPO   ?= https://github.com/vnmakarov/mir.git
MIR_COMMIT ?= dc2c763f1c8bc746102ce87933d866335f9e6c06
CC         ?= cc

tclvar = $(shell . $(TCLCONFIG) && echo $$$(1))
TCL_INCLUDE_SPEC  := $(call tclvar,TCL_INCLUDE_SPEC)
TCL_STUB_LIB_SPEC := $(call tclvar,TCL_STUB_LIB_SPEC)
SHLIB_SUFFIX      := $(call tclvar,TCL_SHLIB_SUFFIX)

# the generated code's Tcl header and symbol table, for this platform's
# types (gen.stamp: regenerated on the first build of a checkout)
GEN_CC = $(CC) $(TCL_INCLUDE_SPEC)

UNAME := $(shell uname -s 2>/dev/null)
ifneq (,$(findstring MINGW,$(UNAME))$(findstring MSYS,$(UNAME)))
LIBS = -lm
else
LIBS = -lm -lpthread -ldl
endif

LIBDIR = ../lib
TARGET = $(LIBDIR)/libjtmir$(SHLIB_SUFFIX)
CFLAGS = -O2 -fPIC -Wall -Wextra -Wno-unused-parameter -DUSE_TCL_STUBS $(TCL_INCLUDE_SPEC) -Imir -I$(LIBDIR)

all: $(TARGET)

mir/libmir.a:
	test -d mir/.git || git clone --quiet --no-checkout $(MIR_REPO) mir
	git -C mir fetch --quiet origin $(MIR_COMMIT) || true
	git -C mir checkout --quiet $(MIR_COMMIT)
	$(MAKE) -C mir libmir.a

gen.stamp: ../tools/gen_rt_tcl.tcl $(LIBDIR)/rt.h $(LIBDIR)/codegen.tcl
	$(TCLSH) ../tools/gen_rt_tcl.tcl $(GEN_CC)
	touch gen.stamp

rt_impl.o: $(LIBDIR)/rt_impl.c $(LIBDIR)/rt.h gen.stamp
	$(CC) $(CFLAGS) -DJT_AOT -DJT_FN= -DJT_DATA= -Wno-unused-variable -c -o $@ $(LIBDIR)/rt_impl.c

jtmir.o: jtmir.c gen.stamp $(LIBDIR)/rt.h mir/libmir.a
	$(CC) $(CFLAGS) -c -o $@ jtmir.c

$(TARGET): jtmir.o rt_impl.o mir/libmir.a
	$(CC) -shared -o $@ jtmir.o rt_impl.o mir/libmir.a $(TCL_STUB_LIB_SPEC) $(LIBS)

clean:
	rm -f jtmir.o rt_impl.o gen.stamp $(TARGET)

distclean: clean
	rm -rf ./mir

.PHONY: all clean distclean
