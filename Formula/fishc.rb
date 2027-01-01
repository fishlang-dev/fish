# fishc, the Fish Lang compiler, from its GitHub release. Named fishc because `fish` is the shell.
# scripts/formula.fsh points the urls and sha256s at each new release.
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
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.5/fishc-0.1.5-arm64-darwin.tar.gz"
      sha256 "4d137debe09e61eda7444eda3fea4adaa350dbacb4a8ec1240656efe5f0597f8"
    end
    on_intel do
      depends_on "openssl@3"
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.5/fishc-0.1.5-x64-darwin.tar.gz"
      sha256 "9260f6e6b0703ffd56d8b92e219f94ed79cc2ce468597cb04c2e12859d98c2eb"
    end
  end

  on_linux do
    depends_on "openssl@3"
    on_arm do
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.5/fishc-0.1.5-arm64-linux.tar.gz"
      sha256 "5cd3557a7b2b20f69c1e4eb483dff837d145d25c75a4c51788fb62eb1ba0dcf9"
    end
    on_intel do
      url "https://github.com/fishlang-dev/fish/releases/download/v0.1.5/fishc-0.1.5-x64-linux.tar.gz"
      sha256 "d0b6cae6a2929e841e79ee5e90986048890dfc33e1479d095c8bd36b65de64bd"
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
