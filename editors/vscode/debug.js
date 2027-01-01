// Debugging a .fsh program: a `fsh` launch configuration is built with `fishc build -g`, or a
// test's harness with `fishc test -g`, then handed to CodeLLDB when it is installed and otherwise
// to the C/C++ extension's debugger, lldb on macOS and gdb elsewhere. The DWARF line tables `-g`
// writes point at the .fsh source, so breakpoints and stepping work in it.
const { execFile } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vscode = require('vscode');

function fishcRun(fishc, args, cwd) {
  return new Promise((resolve) => {
    execFile(fishc, args, { cwd, maxBuffer: 64 * 1024 * 1024 }, (error, stdout, stderr) => resolve({ ok: !error, stdout, stderr: stderr || error?.message || '' }));
  });
}

// Where a debug build of `file` goes, apart from the user's own build output.
function outPath(core, file, suffix) {
  const dir = path.join(os.tmpdir(), 'fsh-debug');
  fs.mkdirSync(dir, { recursive: true });
  return path.join(dir, core.debugBinaryName(file, suffix));
}

// The launch configuration of whichever native debugger is installed, or undefined.
function native(core, config, program, args, cwd) {
  const base = { name: config.name, request: 'launch', program, args, cwd, env: config.env ?? {} };
  const kind = core.nativeDebuggerKind(
    Boolean(vscode.extensions.getExtension(core.CODELLDB)),
    Boolean(vscode.extensions.getExtension(core.CPPTOOLS)),
  );
  if (kind === 'lldb') return { ...base, type: 'lldb' };
  if (kind === 'cppdbg') {
    const environment = Object.entries(base.env).map(([name, value]) => ({ name, value }));
    return { ...base, env: undefined, environment, type: 'cppdbg', MIMode: core.cppdbgMiMode(process.platform) };
  }
  return undefined;
}

function provider(core, fishc, packageDir) {
  return {
    provideDebugConfigurations() {
      return [core.defaultLaunchConfig()];
    },
    // Resolved before VS Code substitutes variables, so the debugger it is turned into gets its own
    // resolving; `${file}` and `${workspaceFolder}`, the variables a .fsh configuration needs, are
    // substituted here. F5 with no launch.json debugs the open file.
    async resolveDebugConfiguration(folder, config) {
      const editor = vscode.window.activeTextEditor;
      if (!config.type && !config.request && !config.name) {
        if (!editor || editor.document.languageId !== 'fsh') return config;
        config = core.defaultLaunchConfig();
      }
      const activeFile = editor?.document.uri.fsPath ?? '';
      const workspaceFolder = folder?.uri.fsPath ?? '';
      const substituted = (value) => typeof value !== 'string' ? value : core.substituteVariables(value, activeFile, workspaceFolder);
      const file = substituted(config.program);
      const fileErr = core.validateDebugProgram(typeof file === 'string' ? file : '');
      if (fileErr !== '') {
        vscode.window.showErrorMessage(fileErr);
        return undefined;
      }
      const dbgErr = core.validateDebuggerInstalled(
        Boolean(vscode.extensions.getExtension(core.CODELLDB)),
        Boolean(vscode.extensions.getExtension(core.CPPTOOLS)),
      );
      if (dbgErr !== '') {
        vscode.window.showErrorMessage(dbgErr);
        return undefined;
      }
      const test = config.test;
      let program;
      let args = config.args ?? [];
      let cwd = substituted(config.cwd) ?? folder?.uri.fsPath ?? path.dirname(file);
      if (typeof test === 'string') {
        const dir = packageDir(file);
        if (!dir) {
          vscode.window.showErrorMessage(core.formatMissingPackage(file));
          return undefined;
        }
        program = outPath(core, file, '-tests');
        const built = await fishcRun(fishc(), core.buildTestDebugArgs(test, program), dir);
        if (!built.ok) return failed(core, built.stderr);
        const index = core.findTestIndex(built.stdout, test);
        if (index === '') return failed(core, core.formatMissingTest(test));
        args = [index];
        cwd = substituted(config.cwd) ?? dir;
      } else {
        program = outPath(core, file, '');
        const built = await fishcRun(fishc(), core.buildDebugArgs(file, program), cwd);
        if (!built.ok) return failed(core, built.stderr);
      }
      return native(core, config, program, args, cwd);
    },
  };
}

function failed(core, output) {
  vscode.window.showErrorMessage(core.formatBuildFailure(output));
  return undefined;
}

// The debug configuration provider, and what the server's Debug lenses run.
function debugging(fishc, packageDir, core) {
  const start = (file, name, test) => {
    const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(file));
    const config = { type: 'fsh', request: 'launch', name, program: file };
    if (test !== undefined) config.test = test;
    return vscode.debug.startDebugging(folder, config);
  };
  return [
    vscode.debug.registerDebugConfigurationProvider('fsh', provider(core, fishc, packageDir)),
    vscode.commands.registerCommand('fsh.debug', (file) => start(file, core.debugFileCommandName(file))),
    vscode.commands.registerCommand('fsh.debugTest', (file, name) => start(file, core.debugTestCommandName(name), name)),
  ];
}

module.exports = { debugging };
