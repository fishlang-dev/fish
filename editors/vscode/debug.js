// Debugging a .fsh program: a `fsh` launch configuration is built with `fishc build -g`, or a
// test's harness with `fishc test -g`, then handed to CodeLLDB when it is installed and otherwise
// to the C/C++ extension's debugger, lldb on macOS and gdb elsewhere. The DWARF line tables `-g`
// writes point at the .fsh source, so breakpoints and stepping work in it.
const { execFile } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vscode = require('vscode');

const CODELLDB = 'vadimcn.vscode-lldb';
const CPPTOOLS = 'ms-vscode.cpptools';

function fishcRun(fishc, args, cwd) {
  return new Promise((resolve) => {
    execFile(fishc, args, { cwd, maxBuffer: 64 * 1024 * 1024 }, (error, stdout, stderr) => resolve({ ok: !error, stdout, stderr: stderr || error?.message || '' }));
  });
}

// Where a debug build of `file` goes, apart from the user's own build output.
function outPath(file, suffix) {
  const dir = path.join(os.tmpdir(), 'fsh-debug');
  fs.mkdirSync(dir, { recursive: true });
  return path.join(dir, `${path.basename(file, '.fsh')}${suffix}`);
}

// The launch configuration of whichever native debugger is installed, or undefined.
function native(config, program, args, cwd) {
  const base = { name: config.name, request: 'launch', program, args, cwd, env: config.env ?? {} };
  if (vscode.extensions.getExtension(CODELLDB)) return { ...base, type: 'lldb' };
  if (vscode.extensions.getExtension(CPPTOOLS)) {
    const environment = Object.entries(base.env).map(([name, value]) => ({ name, value }));
    return { ...base, env: undefined, environment, type: 'cppdbg', MIMode: process.platform === 'darwin' ? 'lldb' : 'gdb' };
  }
  return undefined;
}

function provider(fishc, packageDir) {
  return {
    provideDebugConfigurations() {
      return [{ type: 'fsh', request: 'launch', name: 'Debug the open .fsh file', program: '${file}' }];
    },
    // Resolved before VS Code substitutes variables, so the debugger it is turned into gets its own
    // resolving; `${file}` and `${workspaceFolder}`, the variables a .fsh configuration needs, are
    // substituted here. F5 with no launch.json debugs the open file.
    async resolveDebugConfiguration(folder, config) {
      const editor = vscode.window.activeTextEditor;
      if (!config.type && !config.request && !config.name) {
        if (!editor || editor.document.languageId !== 'fsh') return config;
        config = { type: 'fsh', request: 'launch', name: 'Debug the open .fsh file', program: '${file}' };
      }
      const substituted = (value) => typeof value !== 'string' ? value : value
        .replaceAll('${file}', editor?.document.uri.fsPath ?? '${file}')
        .replaceAll('${workspaceFolder}', folder?.uri.fsPath ?? '${workspaceFolder}');
      const file = substituted(config.program);
      if (typeof file !== 'string' || !file.endsWith('.fsh')) {
        vscode.window.showErrorMessage('A fsh debug configuration names the .fsh file to debug as "program".');
        return undefined;
      }
      if (!vscode.extensions.getExtension(CODELLDB) && !vscode.extensions.getExtension(CPPTOOLS)) {
        vscode.window.showErrorMessage('Debugging Fish needs CodeLLDB (vadimcn.vscode-lldb) or C/C++ (ms-vscode.cpptools) installed.');
        return undefined;
      }
      const test = config.test;
      let program;
      let args = config.args ?? [];
      let cwd = substituted(config.cwd) ?? folder?.uri.fsPath ?? path.dirname(file);
      if (typeof test === 'string') {
        const dir = packageDir(file);
        if (!dir) {
          vscode.window.showErrorMessage(`No fish.toml above ${file}; tests run inside a package.`);
          return undefined;
        }
        program = outPath(file, '-tests');
        const built = await fishcRun(fishc(), ['test', test, '-g', '-o', program], dir);
        if (!built.ok) return failed(built.stderr);
        // Each line is a test's index and name, the index being what the harness runs it by.
        const line = built.stdout.split('\n').find((l) => l.slice(l.indexOf(' ') + 1) === test);
        if (!line) return failed(`no test is named '${test}'`);
        args = [line.slice(0, line.indexOf(' '))];
        cwd = substituted(config.cwd) ?? dir;
      } else {
        program = outPath(file, '');
        const built = await fishcRun(fishc(), ['build', file, '-g', '-o', program], cwd);
        if (!built.ok) return failed(built.stderr);
      }
      return native(config, program, args, cwd);
    },
  };
}

function failed(output) {
  vscode.window.showErrorMessage(`fishc couldn't build the program to debug: ${output.trim()}`);
  return undefined;
}

// The debug configuration provider, and what the server's Debug lenses run.
function debugging(fishc, packageDir) {
  const start = (file, name, test) => {
    const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(file));
    const config = { type: 'fsh', request: 'launch', name, program: file };
    if (test !== undefined) config.test = test;
    return vscode.debug.startDebugging(folder, config);
  };
  return [
    vscode.debug.registerDebugConfigurationProvider('fsh', provider(fishc, packageDir)),
    vscode.commands.registerCommand('fsh.debug', (file) => start(file, `Debug ${path.basename(file)}`)),
    vscode.commands.registerCommand('fsh.debugTest', (file, name) => start(file, `Debug test ${name}`, name)),
  ];
}

module.exports = { debugging };
