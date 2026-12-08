# fishc, the Fish Lang compiler, from its GitHub release. Named fishc because `fish` is the shell.
# scripts/formula.sh points the urls and sha256s at each new release.
class Fishc < Formula
  desc "Compiler for Fish Lang: TypeScript syntax, Rust ownership, native binaries"
  homepage "https://github.com/fishlang-dev/fish"
  license any_of: ["MIT", "Apache-2.0"]

  # fishc hands its LLVM IR to clang: the Command Line Tools' on macOS, Homebrew's llvm on Linux.
  uses_from_macos "llvm"

  # The release binaries load the OpenSSL their runner's Homebrew had: openssl@4 on Apple silicon,
  # openssl@3 on Intel Macs, libssl.so.3 on Linux.
  on_macos do
    on_arm do
      depends_on "openssl@4"
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.4/fishc-0.1.4-arm64-darwin.tar.gz"
      sha256 "5d2e94e4591c1d6de5a4ed6753a55b6534bf82801d4e8b010ac89d4c8cf4c44b"
    end
    on_intel do
      depends_on "openssl@3"
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.4/fishc-0.1.4-x64-darwin.tar.gz"
      sha256 "80fcdc9888d1acb80938b19f2c4cd3ad711a2e5e92bd8af87773fd9ab0bac71b"
    end
  end

  on_linux do
    depends_on "openssl@3"
    on_arm do
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.4/fishc-0.1.4-arm64-linux.tar.gz"
      sha256 "e50ce8b54f691dae7d00773a6fc0064ca5fead05990c1b05bc2f8422b680bd23"
    end
    on_intel do
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.4/fishc-0.1.4-x64-linux.tar.gz"
      sha256 "138a82fcee607ac984ec5e984d739434315e7b84f96e0020703a6fd7af73478c"
    end
  end

  def install
    # The runtime sources stay in share/fishc beside bin, where fishc looks for them.
    prefix.install "bin", "share"
  end

  test do
    (testpath/"hello.fsh").write <<~FISH
      function main() {
        console.log("hello from fish");
      }
    FISH
    system bin/"fishc", "build", "hello.fsh", "-o", "hello"
    assert_equal "hello from fish", shell_output("./hello").strip
  end
end
