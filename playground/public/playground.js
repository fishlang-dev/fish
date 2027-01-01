// The page: the editor, the compiler's answer shown beside it, and share links.
import {
  WORKER_MISSING_STATUS,
  formatMissingShare,
  isValidShareId,
  keyAction,
  renderAnswer,
  sampleProgram,
} from "./playground.core.js";

const editor = document.getElementById("source");
const output = document.getElementById("output");
const problems = document.getElementById("problems");
const explain = document.getElementById("explain");
const status = document.getElementById("status");
const link = document.getElementById("link");
const worker = new Worker("worker.js", { type: "module" });

const host = {
  clearProblems: () => problems.replaceChildren(),
  addProblem: (severity, placeLabel, detail, start, end) => {
    const item = document.createElement("li");
    item.className = severity;
    const place = document.createElement("button");
    place.textContent = placeLabel;
    place.title = "show it in the program";
    place.onclick = () => {
      editor.focus();
      editor.setSelectionRange(start, end);
    };
    item.append(place, detail);
    problems.append(item);
  },
  getSource: () => editor.value,
  setExplain: (text) => { explain.textContent = text; },
  setOutput: (text) => { output.textContent = text; },
  setStatus: (text) => { status.textContent = text; },
};

let busy = false;
function run() {
  if (busy) return;
  busy = true;
  status.textContent = "checking";
  worker.postMessage({ source: editor.value });
}

// The worker can't start when the compiler isn't built.
worker.onerror = () => {
  busy = false;
  status.textContent = WORKER_MISSING_STATUS;
};

worker.onmessage = (event) => {
  busy = false;
  if (event.data.failure !== undefined) {
    status.textContent = "the compiler failed";
    output.textContent = event.data.failure;
    return;
  }
  renderAnswer(host, event.data.answer);
};

async function share() {
  const res = await fetch("api/share", { method: "POST", body: editor.value });
  if (!res.ok) {
    status.textContent = await res.text();
    return;
  }
  const { id } = await res.json();
  const url = new URL(location.href);
  url.search = `?s=${id}`;
  history.replaceState(null, "", url);
  link.value = url.href;
  link.hidden = false;
  link.select();
}

async function load() {
  const id = new URLSearchParams(location.search).get("s");
  if (id === null || !isValidShareId(id)) {
    editor.value = sampleProgram();
    return;
  }
  const res = await fetch(`api/share/${id}`);
  editor.value = res.ok ? await res.text() : formatMissingShare(await res.text());
}

document.getElementById("run").onclick = run;
document.getElementById("share").onclick = share;
editor.addEventListener("keydown", (e) => {
  const action = keyAction(e.key, e.ctrlKey, e.metaKey);
  if (action === "run") {
    e.preventDefault();
    run();
  } else if (action === "indent") {
    e.preventDefault();
    editor.setRangeText("  ", editor.selectionStart, editor.selectionEnd, "end");
  }
});
load().then(run);
