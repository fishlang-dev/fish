const fs = require('node:fs');
const vscode = require('vscode');
const { LanguageClient } = require('vscode-languageclient/node');
const { debugging } = require('./debug.js');
const { testing } = require('./tests.js');

let client;
let core;

function fishc() {
  return core.resolveFishcPath(vscode.workspace.getConfiguration('fsh').get('fishc.path') || '');
}

// The directory holding the fish.toml nearest above `file`, where `fishc test` runs.
function packageDir(file) {
  const dir = core.findPackageDir(file, (p) => fs.existsSync(p));
  return dir === '' ? undefined : dir;
}

// A fishc task on `file`; a `test` task runs the tests of `file`'s package whose names contain
// `test`, from the package's directory.
function task(command, file, folder, test) {
  const spec = core.buildTaskSpec(
    command,
    file,
    vscode.workspace.asRelativePath(file),
    folder.uri.fsPath,
    packageDir(file) ?? '',
    test !== undefined,
    test ?? '',
  );
  const definition = spec.hasTest
    ? { type: 'fishc', command: spec.command, file: spec.file, test: spec.test }
    : { type: 'fishc', command: spec.command, file: spec.file };
  const execution = new vscode.ProcessExecution(fishc(), spec.args, { cwd: spec.cwd });
  const t = new vscode.Task(definition, folder, spec.label, 'fishc', execution, '$fishc');
  if (spec.isBuildGroup) t.group = vscode.TaskGroup.Build;
  return t;
}

// A build, run and check task for the open .fsh file, and any task.json entry of type `fishc`.
const tasks = {
  provideTasks() {
    const editor = vscode.window.activeTextEditor;
    if (!editor || editor.document.languageId !== 'fsh') return [];
    const folder = vscode.workspace.getWorkspaceFolder(editor.document.uri);
    if (!folder) return [];
    return core.defaultTaskCommands().map((command) => task(command, editor.document.uri.fsPath, folder));
  },
  resolveTask(t) {
    const { command, file, test } = t.definition;
    if (!command || !file || typeof t.scope !== 'object') return undefined;
    return task(command, file, t.scope, test);
  },
};

// What the server's code lenses run: `fishc run` on a file, and `fishc test <name>` in its package.
// The test filter matches names containing it, as `fishc test` does.
function lensCommands() {
  return [
    vscode.commands.registerCommand('fsh.run', (file) => {
      const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(file));
      if (folder) vscode.tasks.executeTask(task('run', file, folder));
    }),
    vscode.commands.registerCommand('fsh.runTest', (file, name) => {
      const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(file));
      if (!packageDir(file) || !folder) {
        vscode.window.showErrorMessage(`No fish.toml above ${file}; tests run inside a package.`);
        return;
      }
      vscode.tasks.executeTask(task('test', file, folder, name));
    }),
  ];
}

// The read-only documents `fsh.explainBorrows` opens beside the code, by URI: what the server's
// `fish/explainBorrows` request gave for a file, or for one function in it.
const explanations = new Map();
const explained = new vscode.EventEmitter();
const explanationsProvider = {
  onDidChange: explained.event,
  provideTextDocumentContent: (uri) => explanations.get(uri.toString()) ?? '',
};

// Shows where ownership moves and lends values in `file`, or in the active .fsh editor's file, or
// just in the function `name`, in a read-only pane beside the code. Run again, it shows the file
// as it reads then, unsaved edits included.
async function explainBorrows(file, name) {
  const editor = vscode.window.activeTextEditor;
  const document = typeof file === 'string'
    ? vscode.workspace.textDocuments.find((d) => d.uri.fsPath === file)
    : editor?.document.languageId === 'fsh' ? editor.document : undefined;
  if (!document) {
    vscode.window.showErrorMessage('Open a .fsh file to explain its borrows.');
    return;
  }
  const params = typeof name === 'string' ? { textDocument: { uri: document.uri.toString() }, name } : { textDocument: { uri: document.uri.toString() } };
  let text;
  try {
    ({ text } = await client.sendRequest('fish/explainBorrows', params));
  } catch (e) {
    vscode.window.showErrorMessage(`fishc couldn't explain the borrows: ${e.message}`);
    return;
  }
  const uriPath = core.borrowsUriPath(document.uri.fsPath, typeof name === 'string', typeof name === 'string' ? name : '');
  const shown = vscode.Uri.from({ scheme: core.BORROWS_SCHEME, path: uriPath, query: document.uri.toString() });
  explanations.set(shown.toString(), text);
  explained.fire(shown);
  const pane = await vscode.workspace.openTextDocument(shown);
  await vscode.window.showTextDocument(pane, { viewColumn: vscode.ViewColumn.Beside, preview: true, preserveFocus: true });
}

// The read-only documents `fsh.explain` opens beside the code: what `fishc explain` prints for a
// diagnostic's code, which the server's "Explain" code action passes.
async function explainCode(code) {
  let text;
  try {
    ({ text } = await client.sendRequest('fish/explain', { code }));
  } catch (e) {
    vscode.window.showErrorMessage(`fishc couldn't explain ${code}: ${e.message}`);
    return;
  }
  const shown = vscode.Uri.from({ scheme: core.EXPLAIN_SCHEME, path: core.explainUriPath(code) });
  explanations.set(shown.toString(), text);
  explained.fire(shown);
  const pane = await vscode.workspace.openTextDocument(shown);
  await vscode.window.showTextDocument(pane, { viewColumn: vscode.ViewColumn.Beside, preview: true, preserveFocus: true });
}

// The server gives an "Explain borrows" lens above every function; they show only when
// `fsh.explainBorrows.codeLens` is on.
async function codeLenses(document, token, next) {
  const lenses = await next(document, token);
  const show = Boolean(vscode.workspace.getConfiguration('fsh').get('explainBorrows.codeLens'));
  return lenses?.filter((l) => core.shouldKeepCodeLens(l.command?.command ?? '', show));
}

// The server's toggles, as `initialize` takes them and `workspace/didChangeConfiguration` sends them.
function serverOptions() {
  const config = vscode.workspace.getConfiguration('fsh');
  return core.makeServerOptions(
    config.get('inlayHints.enabled', true),
    config.get('codeLens.enabled', true),
    config.get('lsp.logPath', ''),
  );
}

// Sends the toggles to the running server when one of them changes.
function configurationChanged(e) {
  if (!client || !core.configKeysToWatch().some((s) => e.affectsConfiguration(s))) return;
  const { inlayHints, codeLens, logPath } = serverOptions();
  client.sendNotification('workspace/didChangeConfiguration', { settings: { fsh: { inlayHints: { enabled: inlayHints }, codeLens: { enabled: codeLens }, lsp: { logPath } } } });
}

// The documents the server reads: Fish source, manifests, and the TypeScript files being ported
// unless `fsh.migrationHints.enabled` is off.
function documents() {
  const enabled = vscode.workspace.getConfiguration('fsh').get('migrationHints.enabled', true);
  return core.documentSelectors(enabled).map((item) => {
    const out = {};
    if (item.scheme !== '') out.scheme = item.scheme;
    if (item.language !== '') out.language = item.language;
    if (item.pattern !== '') out.pattern = item.pattern;
    return out;
  });
}

async function activate(context) {
  const [extCore, debugCore] = await Promise.all([
    import('./dist/extension.core.mjs'),
    import('./dist/debug.core.mjs'),
  ]);
  core = extCore;
  context.subscriptions.push(
    vscode.workspace.onDidChangeConfiguration(configurationChanged),
    vscode.tasks.registerTaskProvider('fishc', tasks),
    ...lensCommands(),
    vscode.workspace.registerTextDocumentContentProvider(core.BORROWS_SCHEME, explanationsProvider),
    vscode.commands.registerCommand('fsh.explainBorrows', explainBorrows),
    vscode.workspace.registerTextDocumentContentProvider(core.EXPLAIN_SCHEME, explanationsProvider),
    vscode.commands.registerCommand('fsh.explain', explainCode),
    ...debugging(fishc, packageDir, debugCore),
    ...testing(fishc),
  );
  client = new LanguageClient(
    'fsh',
    'Fish Lang',
    { command: fishc(), args: ['lsp'] },
    { documentSelector: documents(), initializationOptions: serverOptions(), middleware: { provideCodeLenses: codeLenses } },
  );
  return client.start();
}

function deactivate() {
  return client?.stop();
}

module.exports = { activate, deactivate };
