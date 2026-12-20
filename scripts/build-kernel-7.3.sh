#!/bin/bash
# Build the 7.3 kernel with optimizations
# Usage: ./build-kernel-7.3.sh

set -e
set -o pipefail

BLUE='\033[0;34m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KERNEL_VERSION="7.3"

KERNEL_DIR="$BASE_DIR/builds/linux-$KERNEL_VERSION"

# Auto-detect branch and select appropriate config
BRANCH=$(git -C "$BASE_DIR" branch --show-current 2>/dev/null || echo "master")
if [ "$BRANCH" = "generic-build" ]; then
    CONFIG_FILE="$BASE_DIR/configs/config-7.3-generic"
    echo -e "${BLUE}Branch: generic-build - using generic (x86-64) config${NC}"
elif [ "$BRANCH" = "x360" ]; then
    CONFIG_FILE="$BASE_DIR/configs/config-7.3-x360"
    echo -e "${BLUE}Branch: x360 - using HP Chromebook x360 14b (JOXER, i3-N305) config${NC}"
elif [ "$BRANCH" = "pixel-slate" ]; then
    CONFIG_FILE="$BASE_DIR/configs/config-7.3-pixel-slate"
    echo -e "${BLUE}Branch: pixel-slate - using Pixel Slate (camera + audio optimized) config${NC}"
else
    CONFIG_FILE="$BASE_DIR/configs/config-7.3-march-native"
    echo -e "${BLUE}Branch: $BRANCH - using march=native config${NC}"
fi

if [ ! -d "$KERNEL_DIR" ]; then
    echo -e "${RED}Error: Kernel directory not found: $KERNEL_DIR${NC}"
    exit 1
fi

cd "$KERNEL_DIR"

# Copy config if it doesn't exist
if [ ! -f .config ]; then
    if [ -f "$CONFIG_FILE" ]; then
        echo -e "${BLUE}Copying config from $CONFIG_FILE...${NC}"
        cp "$CONFIG_FILE" .config
    else
        echo -e "${YELLOW}Warning: No config file found at $CONFIG_FILE${NC}"
        echo -e "${YELLOW}Using existing .config in kernel directory or default config${NC}"
    fi
fi

# Show build configuration
echo -e "${BLUE}Build Configuration:${NC}"
echo "  Kernel Version: $KERNEL_VERSION"
echo "  Build Directory: $KERNEL_DIR"
echo "  Compiler: Clang/LLVM"
echo "  Jobs: $(nproc)"
echo ""

# Verify critical optimizations are enabled based on branch
echo -e "${BLUE}Verifying optimizations...${NC}"

# Check march settings per branch
if [ "$BRANCH" = "master" ] || [ "$BRANCH" = "march-native" ] || [ "$BRANCH" = "linux-7.3" ]; then
    if grep -q "CONFIG_X86_NATIVE_CPU=y" .config; then
        echo -e "${GREEN}✓ march=native enabled (CONFIG_X86_NATIVE_CPU)${NC}"
    else
        echo -e "${YELLOW}⚠ march=native not found in config, will apply via KCFLAGS${NC}"
    fi
elif [ "$BRANCH" = "x360" ]; then
    if grep -q "CONFIG_X86_NATIVE_CPU=y" .config; then
        echo -e "${RED}✗ CONFIG_X86_NATIVE_CPU=y would tune for the BUILD HOST, not the JOXER - fix the config${NC}"
        exit 1
    fi
    echo -e "${GREEN}✓ march=alderlake (Gracemont, minus features the N305 lacks) for JOXER${NC}"
elif [ "$BRANCH" = "pixel-slate" ]; then
    echo -e "${GREEN}✓ march=skylake optimizations will be applied (Pixel Slate - Kaby Lake)${NC}"
else
    echo -e "${YELLOW}⚠ Using generic x86-64 optimizations on $BRANCH branch${NC}"
fi

# Check LTO status
if grep -q "CONFIG_LTO_CLANG_FULL=y" .config; then
    echo -e "${GREEN}✓ Full LTO enabled (CONFIG_LTO_CLANG_FULL)${NC}"
elif grep -q "CONFIG_LTO_NONE=y" .config; then
    echo -e "${YELLOW}⚠ LTO disabled (CONFIG_LTO_NONE)${NC}"
else
    echo -e "${YELLOW}⚠ LTO status unknown${NC}"
fi

echo ""
echo -e "${BLUE}Starting kernel build...${NC}"
echo ""

# Set architecture-specific optimizations
if [ "$BRANCH" = "x360" ]; then
    # i3-N305 (Alder Lake-N, 8x Gracemont). clang's alderlake also enables
    # HRESET/KL/WIDEKL/CLDEMOTE/SGX/PCONFIG/PTWRITE, absent from the N305's
    # cpuinfo, so switch those off. No AVX-512 in either.
    echo -e "${BLUE}Applying Alder Lake-N (Gracemont) optimizations for the x360 (JOXER)...${NC}"
    KCFLAGS="-march=alderlake -mtune=alderlake -mno-hreset -mno-kl -mno-widekl -mno-cldemote -mno-sgx -mno-pconfig -mno-ptwrite"
elif [ "$BRANCH" = "pixel-slate" ]; then
    echo -e "${BLUE}Applying Skylake (Kaby Lake) optimizations for Pixel Slate...${NC}"
    KCFLAGS="-march=skylake -mtune=skylake"
elif [ "$BRANCH" = "master" ] || [ "$BRANCH" = "march-native" ] || [ "$BRANCH" = "linux-7.3" ]; then
    echo -e "${BLUE}Applying march=native optimizations...${NC}"
    KCFLAGS="-march=native"
fi

export KCFLAGS

# Auto-detect LLVM version
if command -v clang-19 &> /dev/null; then
    LLVM_VERSION="-19"
elif command -v clang-20 &> /dev/null; then
    LLVM_VERSION="-20"
elif command -v clang-18 &> /dev/null; then
    LLVM_VERSION="-18"
else
    LLVM_VERSION=""  # Use system default clang
fi

echo -e "${BLUE}Using LLVM version: ${LLVM_VERSION:-system default}${NC}"
echo -e "${BLUE}KCFLAGS: ${KCFLAGS}${NC}"

# Enable ccache if available
if command -v ccache &> /dev/null; then
    export CCACHE_DIR="$HOME/.cache/ccache"
    echo -e "${BLUE}ccache enabled (cache dir: $CCACHE_DIR)${NC}"
    USE_CCACHE="ccache"
else
    USE_CCACHE=""
fi

# Clean up old 7.3 build logs
echo -e "${BLUE}Cleaning old 7.3 build logs...${NC}"
find "$BASE_DIR" -maxdepth 1 -name "build-7.3-*.log" -type f -delete 2>/dev/null || true
echo -e "${GREEN}✓ Old logs removed${NC}"

# Set up log file
LOG_FILE="$BASE_DIR/build-7.3-$(date +%Y%m%d-%H%M%S).log"

# Build and capture output
{
    echo "Build started at $(date)"
    echo "Branch: $BRANCH"
    echo "Kernel Version: $KERNEL_VERSION"
    echo "LLVM Version: ${LLVM_VERSION:-system default}"
    echo "KCFLAGS: ${KCFLAGS}"
    echo "ccache: ${USE_CCACHE:-disabled}"
    echo ""
    # LOCALVERSION= suppresses the "-dirty" suffix that scripts/setlocalversion
    # would otherwise append (our patches modify the kernel tree without
    # committing them into Linus's git history, which is expected).
    make LOCALVERSION= LLVM=${LLVM_VERSION} HOSTCC=gcc HOSTCXX=g++ CC="${USE_CCACHE} clang${LLVM_VERSION}" -j$(nproc)
    echo ""
    echo "Build completed at $(date)"
} 2>&1 | tee "$LOG_FILE"

echo ""
echo -e "${GREEN}✓ Kernel build completed successfully!${NC}"
echo -e "${BLUE}Build log saved to: $LOG_FILE${NC}"
