# Top-level convenience Makefile for OpenROAD-flow-scripts.
#
# Single entry point for building the tools and their dependencies and for
# running the RTL-to-GDS flow.  Run "make help" for the full usage.

.DEFAULT_GOAL := help

# ==============================================================================
# Configuration (override on the command line with VAR=VALUE)
# ==============================================================================

# Prefix for the source-built dependencies (cmake, tcl, cudd, lemon,
# or-tools, fetch-cache, qt5).
DEPS_PREFIX ?= $(HOME)/orfs-deps

# Qt5 (GUI toolkit) locations.
QT5_PREFIX ?= $(DEPS_PREFIX)/qt5
QT5_SRC ?= $(DEPS_PREFIX)/qt5-src

# Homebrew prefix (dependency bottles and LLVM).
BREW_PREFIX ?= $(shell command -v brew >/dev/null 2>&1 && brew --prefix)

# Parallel jobs for compilation.
BUILD_THREADS ?= $(shell nproc --all 2>/dev/null || echo 4)

# Flow design; any flow/designs/<platform>/<design>/config.mk works.
DESIGN_CONFIG ?= ./designs/nangate45/gcd/config.mk

# --- Internal ----------------------------------------------------------------

QT_VERSION := 5.15.19
QTBASE_SRC = $(QT5_SRC)/qtbase-everywhere-src-$(QT_VERSION)
QTCHARTS_SRC = $(QT5_SRC)/qtcharts-everywhere-src-$(QT_VERSION)
QTCHARTS_BUILD = $(QT5_SRC)/qtcharts-build

# Runtime library path for the Qt host tools (qmake/moc/rcc/uic).
# NB: never add $(BREW_PREFIX)/lib here; its libxml2.so.16 shadows the SDK
# lld's copy and breaks the linker.
QT_HOST_LIBS = $(BREW_PREFIX)/opt/pcre2/lib:$(BREW_PREFIX)/opt/zstd/lib:$(BREW_PREFIX)/opt/zlib/lib

DEPS_INSTALLER = tools/OpenROAD/etc/DependencyInstaller.sh
OPENROAD_BUILDER = tools/OpenROAD/etc/Build.sh

.PHONY: help all deps deps-base deps-common qt5 tools openroad yosys klayout \
        flow gui clean clean-flow
.NOTPARALLEL:

# ==============================================================================
# Help
# ==============================================================================

help:
	@echo "OpenROAD-flow-scripts: top-level build and flow driver"
	@echo ""
	@echo "Usage: make [TARGET] [VAR=VALUE ...]"
	@echo ""
	@echo "Main targets:"
	@echo "  all           Build everything: dependencies, Qt5 and all tools."
	@echo "  tools         Build all tools: openroad, yosys and klayout."
	@echo "  flow          Run the RTL-to-GDS flow for DESIGN_CONFIG"
	@echo "                (default: nangate45/gcd)."
	@echo "  gui           Run the flow, then open the final database in the"
	@echo "                OpenROAD GUI (served over VNC on HarmonyOS)."
	@echo "  help          Show this help."
	@echo ""
	@echo "Tools (components):"
	@echo "  openroad      Build and install OpenROAD into tools/install/OpenROAD."
	@echo "                The GUI is enabled automatically when Qt5 is present"
	@echo "                (build it with 'make qt5')."
	@echo "  yosys         Build and install Yosys into tools/install/yosys."
	@echo "  klayout       Install the klayout Python module (GDS merge, DRC/LVS)."
	@echo ""
	@echo "Dependencies:"
	@echo "  deps          All dependencies: Homebrew packages + source builds"
	@echo "                into DEPS_PREFIX. Idempotent; installed parts are"
	@echo "                skipped."
	@echo "  deps-base     Homebrew system packages only."
	@echo "  deps-common   Source-built dependencies into DEPS_PREFIX:"
	@echo "                cmake 4.4.4, tcl 8.6.18, cudd, lemon, or-tools 9.15"
	@echo "                and the CMake FetchContent cache."
	@echo "  qt5           Qt 5.15.19 (qtbase + qtcharts) into DEPS_PREFIX/qt5."
	@echo "                Requires the patched source tree in QT5_SRC."
	@echo ""
	@echo "Flow targets:"
	@echo "  flow          Synthesis through routed GDS (yosys -> floorplan ->"
	@echo "                place -> cts -> route -> finish).  Incremental:"
	@echo "                completed stages are skipped."
	@echo "  gui           'flow' + open 6_final.odb in the GUI.  On HarmonyOS"
	@echo "                the GUI runs as a VNC server on the first free port"
	@echo "                from 5900; connect any VNC client to this machine"
	@echo "                to view it.  Blocks until the window is closed."
	@echo ""
	@echo "Housekeeping:"
	@echo "  clean         Remove the flow results/logs/reports/objects for"
	@echo "                DESIGN_CONFIG (same as clean-flow)."
	@echo "  clean-flow    Same as clean."
	@echo ""
	@echo "Variables (override with VAR=VALUE on the command line):"
	@echo "  DEPS_PREFIX     Dependency install prefix (default: ~/orfs-deps)."
	@echo "  QT5_SRC         Qt source tree (default: \$$DEPS_PREFIX/qt5-src)."
	@echo "  BUILD_THREADS   Parallel compilation jobs (default: all cores)."
	@echo "  DESIGN_CONFIG   Flow design config."
	@echo ""
	@echo "GUI runtime variables (export before running openroad -gui):"
	@echo "  OPENROAD_GUI_SIZE  VNC framebuffer size, WIDTHxHEIGHT"
	@echo "                     (default: 3120x2080)."
	@echo "  QT_QPA_PLATFORM    Override the Qt platform plugin entirely."
	@echo ""
	@echo "Examples:"
	@echo "  make deps qt5 openroad                 # first build, with GUI"
	@echo "  make all                               # everything"
	@echo "  make flow DESIGN_CONFIG=./designs/nangate45/ibex/config.mk"
	@echo "  make gui                               # flow + GUI over VNC"
	@echo ""

# ==============================================================================
# Dependencies
# ==============================================================================

deps: deps-base deps-common

deps-base:
	$(DEPS_INSTALLER) -cmake -base

deps-common:
	$(DEPS_INSTALLER) -cmake -common -prefix=$(DEPS_PREFIX)

# Qt 5.15.19: qtbase + qtcharts from the patched source tree in QT5_SRC.
# "make install" (qmake's qinstall) drops the linker-attached HarmonyOS code
# signature, so every installed binary/library/plugin is re-copied with cp -f
# from the signed build tree.
qt5:
	@test -x "$(QTBASE_SRC)/configure" || { \
	  echo "[ERROR] Qt source tree not found: $(QTBASE_SRC)"; \
	  echo "        QT5_SRC must contain the patched qtbase and qtcharts"; \
	  echo "        $(QT_VERSION) sources (default: \$$DEPS_PREFIX/qt5-src)."; \
	  exit 1; }
	@if [ ! -f "$(QTBASE_SRC)/.qmake.cache" ]; then \
	  echo "[INFO] Configuring qtbase in $(QTBASE_SRC)"; \
	  cd "$(QTBASE_SRC)" && \
	  LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	  ./configure -prefix "$(QT5_PREFIX)" -platform linux-clang-libc++ \
	    -opensource -confirm-license -release \
	    -nomake tests -nomake examples \
	    -no-opengl -no-xcb -no-dbus -no-cups -no-icu -no-gtk \
	    -no-warnings-are-errors; \
	fi
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTBASE_SRC)" -j$(BUILD_THREADS)
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTBASE_SRC)" install
	cp -f $(QTBASE_SRC)/bin/* "$(QT5_PREFIX)/bin/"
	cp -f $(QTBASE_SRC)/lib/libQt5*.so* "$(QT5_PREFIX)/lib/"
	cp -rf $(QTBASE_SRC)/plugins/* "$(QT5_PREFIX)/plugins/"
	mkdir -p "$(QT5_PREFIX)/lib"
	cp -Lf $(BREW_PREFIX)/opt/pcre2/lib/libpcre2-16.so.0 "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/zstd/lib/libzstd.so.1 "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/zlib/lib/libz.so "$(QT5_PREFIX)/lib/"
	cp -Lf $(BREW_PREFIX)/opt/libpng/lib/libpng16.so.16 "$(QT5_PREFIX)/lib/"
	@if [ ! -f "$(QTCHARTS_BUILD)/Makefile" ]; then \
	  echo "[INFO] Configuring qtcharts in $(QTCHARTS_BUILD)"; \
	  mkdir -p "$(QTCHARTS_BUILD)"; \
	  cd "$(QTCHARTS_BUILD)" && \
	  LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	  "$(QT5_PREFIX)/bin/qmake" "$(QTCHARTS_SRC)/qtcharts.pro"; \
	fi
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTCHARTS_BUILD)" -j$(BUILD_THREADS)
	LD_LIBRARY_PATH="$(QT_HOST_LIBS):$$LD_LIBRARY_PATH" \
	$(MAKE) -C "$(QTCHARTS_BUILD)" install
	cp -f $(QTCHARTS_BUILD)/lib/libQt5*.so* "$(QT5_PREFIX)/lib/"
	@echo "[INFO] Qt installed in $(QT5_PREFIX)"

# ==============================================================================
# Tools
# ==============================================================================

tools: openroad yosys klayout

all: deps qt5 tools

# OpenROAD: etc/Build.sh selects the CMake build automatically on HarmonyOS
# and installs into tools/install/OpenROAD, restoring the signed binaries
# itself.  The GUI is enabled when Qt5 is installed (make qt5).
openroad:
	$(OPENROAD_BUILDER) -prefix=$(CURDIR)/tools/install/OpenROAD \
	  -threads=$(BUILD_THREADS)

# Yosys: build_openroad.sh knows the HarmonyOS flags; -s skips OpenROAD,
# -o selects the local (non-Docker) build.  --no_init skips the recursive
# git-submodule update: the sv-elab/slang submodule trees are already
# populated from the FetchContent cache and GitHub clones are unreliable.
yosys:
	./build_openroad.sh --no_init -o -s -t $(BUILD_THREADS)

# klayout: Python module built from the patched sdist in tools/klayout.
# --break-system-packages: the Homebrew python marks itself externally
# managed (PEP 668); installing into it is intended here.
klayout:
	PATH="$(BREW_PREFIX)/opt/llvm/bin:$$PATH" \
	CFLAGS="-O2 -fno-emulated-tls -I$(BREW_PREFIX)/include" \
	CXXFLAGS="-O2 -fno-emulated-tls -I$(BREW_PREFIX)/include" \
	python3 -m pip install --break-system-packages --force-reinstall \
	  ./tools/klayout

# ==============================================================================
# Flow
# ==============================================================================

flow:
	$(MAKE) -C flow DESIGN_CONFIG=$(DESIGN_CONFIG)

gui:
	$(MAKE) -C flow DESIGN_CONFIG=$(DESIGN_CONFIG)
	$(MAKE) -C flow DESIGN_CONFIG=$(DESIGN_CONFIG) gui_final

clean: clean-flow

clean-flow:
	$(MAKE) -C flow DESIGN_CONFIG=$(DESIGN_CONFIG) clean
