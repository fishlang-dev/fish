// The study's page: consent, then each task's Rust program beside its Fish translation, compiled
// by the playground's compiler in a worker. With consent, each start, compile, solve and give-up
// is sent to the server; without it, nothing is.
import {
  GIVEUP_VERDICT,
  WORKER_MISSING_VERDICT,
  encodeEvent,
  isRunShortcut,
  renderStudyAnswer,
} from "./study.core.js";

const $ = (id) => document.getElementById(id);
const worker = new Worker("/compiler/worker.js", { type: "module" });
let tasks = [];
let session = null;
let current = null;
let startedAt = 0;
let busy = false;

async function record(kind, codes = []) {
  if (session === null || current === null) return;
  const body = encodeEvent(session, current.id, kind, codes, Math.round(performance.now() - startedAt));
  try {
    await fetch("/api/events", { method: "POST", headers: { "content-type": "application/json" }, body });
  } catch {
    // A lost event costs the study a data point, never the participant their task.
  }
}

const host = {
  clearProblems: () => $("problems").replaceChildren(),
  addProblem: (severity, text) => {
    const item = document.createElement("li");
    item.className = severity;
    item.textContent = text;
    $("problems").append(item);
  },
  setOutput: (text) => { $("output").textContent = text; },
  setVerdict: (text) => { $("verdict").textContent = text; },
  recordEvent: (kind, codes) => { record(kind, codes); },
};

function showTasks() {
  $("consent").hidden = true;
  $("task").hidden = true;
  $("list").hidden = false;
  const list = $("tasks");
  list.replaceChildren();
  tasks.forEach((t) => {
    const item = document.createElement("li");
    const open = document.createElement("button");
    open.textContent = t.title;
    open.onclick = () => openTask(t);
    item.append(open, ` ${t.goal}`);
    list.append(item);
  });
}

function openTask(t) {
  current = t;
  startedAt = performance.now();
  $("list").hidden = true;
  $("task").hidden = false;
  $("title").textContent = t.title;
  $("goal").textContent = t.goal;
  $("rust").textContent = t.rust;
  $("source").value = t.fish;
  $("output").textContent = "";
  $("problems").replaceChildren();
  $("verdict").textContent = "";
  record("start");
}

// The worker can't start when the playground's compiler isn't built.
worker.onerror = () => {
  busy = false;
  $("verdict").textContent = WORKER_MISSING_VERDICT;
};

worker.onmessage = (event) => {
  busy = false;
  if (event.data.failure !== undefined) $("output").textContent = event.data.failure;
  else renderStudyAnswer(host, event.data.answer, current.expect);
};

function run() {
  if (busy) return;
  busy = true;
  $("verdict").textContent = "checking";
  worker.postMessage({ source: $("source").value });
}

async function begin(agreed) {
  if (agreed) {
    const res = await fetch("/api/sessions", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ consent: true }) });
    if (res.ok) session = (await res.json()).id;
  }
  showTasks();
}

$("agree").onclick = () => begin(true);
$("decline").onclick = () => begin(false);
$("run").onclick = run;
$("back").onclick = showTasks;
$("giveup").onclick = () => {
  record("giveup");
  $("source").value = current.solution;
  $("verdict").textContent = GIVEUP_VERDICT;
};
$("source").addEventListener("keydown", (e) => {
  if (isRunShortcut(e.key, e.ctrlKey, e.metaKey)) {
    e.preventDefault();
    run();
  }
});
fetch("/api/tasks").then((r) => r.json()).then((all) => { tasks = all; });
