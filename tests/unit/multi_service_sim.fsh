// Multi-service deterministic simulation tests (std:sim SimCluster):
// distinct virtual IPs, simulated DNS hostname resolution, outbound source IP attribution,
// symmetric and directional (asymmetric) partitions, per-link delay/drop/UDP reorder faults,
// independent node crash/restart lifecycle, bit-identical replay per FISH_SIM_SEED, and zero leaks.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { hostTarget } from "../../src/target.fsh";
import { removed, scratch, text, write } from "./support.fsh";

function envWith(extra: [string, string][]): { [name: string]: string } {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env)) {
    if (k !== "FISH_SIM_SEED" && k !== "FISH_LEAKS") env[k] = v;
  }
  for (const [k, v] of extra) env[k] = v;
  return env;
}

function runBin(
  bin: string,
  cwd: string,
  extra: [string, string][],
): { code: i64; out: string; err: string } {
  const ran = spawnSync(bin, [], { cwd, env: envWith(extra) });
  assert(ran.error === null, `can't run ${bin}: ${ran.error?.message ?? ""}`);
  return {
    code: ran.status ?? -1,
    out: text(ran.stdout),
    err: text(ran.stderr),
  };
}

test(
  "SimCluster runs multiple services over distinct virtual IPs and hostnames with partitions, per-link faults, crash/restart, bit-identical replay, and zero leaks",
  () => {
    const dir = scratch("fish-multi-service-sim-");
    try {
      const file = join(dir, "cluster_sim.fsh");
      write(
        file,
        `import { lookup } from "std:dns/promises";
import { cluster, enabled, now, seed, type SimNodeContext } from "std:sim";

async function sendTcp(host: string, port: i64, msg: string): Promise<string> {
  try {
    const conn = await TcpStream.connect(host, port);
    await conn.write(new TextEncoder().encode(msg));
    const reply = await conn.read(256);
    return new TextDecoder().decode(reply);
  } catch (e) {
    return \`err:\${e.code.length > 0 ? e.code : e.message}\`;
  }
}

async function main(): Promise<void> throws IoError {
  console.log(\`meta enabled=\${enabled()} seed=\${seed()}\`);

  const c = cluster();
  type TestState = {
    backendSeq: Atomic<i64>;
    backendPeers: Lock<string[]>;
    metricsReceived: Lock<string[]>;
    backendUdpGot: Lock<string[]>;
    frontendUdpGot: Lock<string[]>;
    backendReady: Atomic<i64>;
    frontendReady: Atomic<i64>;
    metricsReady: Atomic<i64>;
  };
  const st = shared<TestState>({
    backendSeq: new Atomic<i64>(0),
    backendPeers: new Lock<string[]>([]),
    metricsReceived: new Lock<string[]>([]),
    backendUdpGot: new Lock<string[]>([]),
    frontendUdpGot: new Lock<string[]>([]),
    backendReady: new Atomic<i64>(0),
    frontendReady: new Atomic<i64>(0),
    metricsReady: new Atomic<i64>(0),
  });

  // Backend service on 10.0.0.2: TCP echo/counter on :9001 + UDP receiver on :9002.
  const stBack = st.clone();
  c.node("backend", "10.0.0.2", async (ctx: SimNodeContext): Promise<void> throws IoError => {
    const tcp = await TcpListener.bind(ctx.ip, 9001);
    const udp = await UdpSocket.bind(ctx.ip, 9002);
    const udpSig = ctx.signal.clone();
    const udpSt = stBack.clone();
    const udpLoop = spawn(async (): Promise<void> => {
      while (!udpSig.aborted) {
        try {
          const got = await udp.receiveFrom(udpSig);
          const payload = new TextDecoder().decode(got.bytes);
          const line = \`\${got.host}:\${payload}\`;
          udpSt.backendUdpGot.update((arr) => {
            arr.push(line);
          });
          if (payload.startsWith("echo:")) {
            await udp.sendTo(
              new TextEncoder().encode(\`pong:\${payload.slice(5)}\`),
              got.host,
              got.port,
            );
          }
        } catch (_e) {
          break;
        }
      }
    });

    stBack.backendReady.store(ctx.restartCount + 1);
    ctx.log("ready", \`tcp=:9001 udp=:9002 gen=\${ctx.restartCount}\`);

    try {
      while (!ctx.signal.aborted) {
        let stream: TcpStream;
        try {
          stream = await tcp.accept(ctx.signal);
        } catch (_e) {
          break;
        }
        const peer = stream.peerAddr().host.clone();
        stBack.backendPeers.update((arr) => {
          arr.push(peer);
        });
        try {
          const reqBytes = await stream.read(256, ctx.signal);
          const req = new TextDecoder().decode(reqBytes);
          const n = stBack.backendSeq.add(1) + 1;
          ctx.log("tcp.req", \`#\${n} \${req}\`);
          await stream.write(
            new TextEncoder().encode(\`ack:\${req}#\${n}:gen\${ctx.restartCount}\`),
            ctx.signal,
          );
        } catch (_e) {
          // Connection reset or aborted during crash.
        }
      }
    } finally {
      await udpLoop;
    }
  });

  // Frontend gateway on 10.0.0.1: TCP gateway on :8080 forwarding to "backend":9001.
  const stFront = st.clone();
  c.node("frontend", "10.0.0.1", async (ctx: SimNodeContext): Promise<void> throws IoError => {
    const tcp = await TcpListener.bind(ctx.ip, 8080);
    const udpRx = await UdpSocket.bind(ctx.ip, 8082);
    const udpTx = await UdpSocket.bind(ctx.ip, 0);
    const udpSig = ctx.signal.clone();
    const udpSt = stFront.clone();
    const udpLoop = spawn(async (): Promise<void> => {
      while (!udpSig.aborted) {
        try {
          const got = await udpRx.receiveFrom(udpSig);
          const payload = new TextDecoder().decode(got.bytes);
          udpSt.frontendUdpGot.update((arr) => {
            arr.push(\`\${got.host}:\${payload}\`);
          });
        } catch (_e) {
          break;
        }
      }
    });

    stFront.frontendReady.store(ctx.restartCount + 1);
    ctx.log("ready", \`tcp=:8080 udp=:8082\`);

    try {
      while (!ctx.signal.aborted) {
        let stream: TcpStream;
        try {
          stream = await tcp.accept(ctx.signal);
        } catch (_e) {
          break;
        }
        try {
          const reqBytes = await stream.read(256, ctx.signal);
          const req = new TextDecoder().decode(reqBytes);
          if (req.startsWith("udp-burst:")) {
            const count = 6;
            for (let i = 0; i < count; i++) {
              await udpTx.sendTo(
                new TextEncoder().encode(\`p\${i}\`),
                "backend",
                9002,
              );
            }
            await stream.write(new TextEncoder().encode("burst-sent"), ctx.signal);
          } else if (req.startsWith("udp-ping:")) {
            await udpTx.sendTo(
              new TextEncoder().encode(\`echo:\${req.slice(9)}\`),
              "backend",
              9002,
            );
            await stream.write(new TextEncoder().encode("ping-sent"), ctx.signal);
          } else if (req.startsWith("metric:")) {
            await udpTx.sendTo(
              new TextEncoder().encode(req),
              "metrics",
              9100,
            );
            await stream.write(new TextEncoder().encode("metric-sent"), ctx.signal);
          } else if (req.startsWith("alias:")) {
            const resp = await sendTcp("api.internal", 9001, req);
            await stream.write(new TextEncoder().encode(\`gw(\${resp})\`), ctx.signal);
          } else {
            const resp = await sendTcp("backend", 9001, req);
            await stream.write(new TextEncoder().encode(\`gw(\${resp})\`), ctx.signal);
          }
        } catch (_e) {
          // Aborted or reset.
        }
      }
    } finally {
      await udpLoop;
    }
  });

  // Metrics sink on 10.0.0.3: UDP receiver on :9100 (stays reachable during frontend<->backend partition).
  const stMetrics = st.clone();
  c.node("metrics", "10.0.0.3", async (ctx: SimNodeContext): Promise<void> throws IoError => {
    const udp = await UdpSocket.bind(ctx.ip, 9100);
    stMetrics.metricsReady.store(1);
    while (!ctx.signal.aborted) {
      try {
        const got = await udp.receiveFrom(ctx.signal);
        const line = \`\${got.host}:\${new TextDecoder().decode(got.bytes)}\`;
        stMetrics.metricsReceived.update((arr) => {
          arr.push(line);
        });
      } catch (_e) {
        break;
      }
    }
  });

  c.addAlias("api.internal", "backend");
  await c.startAll();

  while (
    st.backendReady.load() === 0 ||
    st.frontendReady.load() === 0 ||
    st.metricsReady.load() === 0
  ) {
    await sleep(1);
  }

  // 1. Verify simulated DNS resolution (both cluster.resolve and std:dns/promises lookup).
  const dnsBackend = await lookup("backend");
  const dnsAlias = await lookup("api.internal");
  console.log(\`dns backend=\${dnsBackend.address} alias=\${dnsAlias.address} resolve=\${c.resolve("frontend") ?? ""}\`);

  // 2. Normal request through frontend -> backend over simulated hostname and alias.
  const r1 = await sendTcp("frontend", 8080, "req1");
  const rAlias = await sendTcp("frontend", 8080, "alias:req2");
  let firstPeers = "";
  st.backendPeers.update((arr) => {
    firstPeers = arr.join(",");
  });
  console.log(\`normal r1=\${r1} alias=\${rAlias} peers=\${firstPeers}\`);

  // 3. Symmetric node-to-node partition: blocks frontend <-> backend, does NOT block frontend -> metrics!
  c.partition("frontend", "backend");
  const rPart = await sendTcp("frontend", 8080, "during-part");
  const rMetric = await sendTcp("frontend", 8080, "metric:alive");
  await sleep(10);
  let metricLog = "";
  st.metricsReceived.update((arr) => {
    metricLog = arr.join(",");
  });
  console.log(\`partitioned rPart=\${rPart} metric=\${rMetric} metrics=\${metricLog}\`);

  // 4. Heal symmetric partition and verify recovery.
  c.heal("frontend", "backend");
  const rHealed = await sendTcp("frontend", 8080, "after-heal");
  console.log(\`healed rHealed=\${rHealed}\`);

  // 5. Directional (asymmetric) partition: block frontend -> backend only, allow backend -> frontend!
  st.backendUdpGot.update((arr) => { arr.length = 0; });
  st.frontendUdpGot.update((arr) => { arr.length = 0; });
  c.partition("frontend", "backend", true);
  // frontend -> backend UDP is blocked:
  await sendTcp("frontend", 8080, "udp-ping:blocked");
  // backend -> frontend UDP still succeeds!
  const directBack = await UdpSocket.bind("10.0.0.2", 0);
  await directBack.sendTo(new TextEncoder().encode("from-backend"), "10.0.0.1", 8082);
  await sleep(15);
  let dirBackCount: usize = 0;
  let dirFrontItems = "";
  st.backendUdpGot.update((arr) => { dirBackCount = arr.length; });
  st.frontendUdpGot.update((arr) => { dirFrontItems = arr.join(","); });
  console.log(\`directional backGot=\${dirBackCount} frontGot=\${dirFrontItems}\`);
  c.heal("frontend", "backend", true);

  // 5b. Directional partition with in-flight delayed TCP data:
  // A -> B in-flight data is dropped silently without poisoning B -> A or post-heal A -> B.
  const inflightListener = await TcpListener.bind("10.0.0.2", 9095);
  const inflightServer = spawn(async (): Promise<string> throws IoError => {
    const srv = await inflightListener.accept();
    // Wait past the dropped in-flight packet's delivery time, then send B -> A.
    await sleep(30);
    await srv.write(new TextEncoder().encode("rev-ok"));
    // Now read post-heal A -> B message on the same connection.
    const got = await srv.read(64);
    return new TextDecoder().decode(got);
  });
  const inflightClient = await TcpStream.connect("10.0.0.2", 9095);
  const cliHost = inflightClient.localAddr().host.clone();
  c.setLinkFaults(cliHost, "10.0.0.2", { delayMinMs: 20, delayMaxMs: 20 });
  // Queue delayed A -> B data, then inject directional partition A -> B before delivery!
  await inflightClient.write(new TextEncoder().encode("dropped-in-flight"));
  c.partition(cliHost, "10.0.0.2", true);
  // Reverse direction B -> A must still succeed without ECONNRESET!
  const revGot = new TextDecoder().decode(await inflightClient.read(64));
  // Heal directional partition and verify A -> B works again on the same connection!
  c.heal(cliHost, "10.0.0.2", true);
  c.clearLinkFaults(cliHost, "10.0.0.2");
  await inflightClient.write(new TextEncoder().encode("post-heal-ok"));
  const srvGot = await inflightServer;
  console.log(\`inflight-dir rev=\${revGot} srv=\${srvGot}\`);

  // 6. Seeded per-link delay, drop rate, and UDP reorder between frontend and backend.
  st.backendUdpGot.update((arr) => { arr.length = 0; });
  c.setLinkFaults("frontend", "backend", { delayMinMs: 5, delayMaxMs: 25, dropRate: 0.35 });
  let dropResults: string[] = [];
  for (let i = 0; i < 6; i++) {
    dropResults.push(await sendTcp("frontend", 8080, \`d\${i}\`));
  }
  console.log(\`drops t=\${now()} results=\${dropResults.join("|")}\`);

  c.clearLinkFaults("frontend", "backend");
  c.setLinkFaults("frontend", "backend", { delayMinMs: 1, delayMaxMs: 5, reorderRate: 0.9 });
  await sendTcp("frontend", 8080, "udp-burst:6");
  await sleep(100);
  let udpOrder = "";
  st.backendUdpGot.update((arr) => { udpOrder = arr.join(","); });
  console.log(\`udp-reorder t=\${now()} order=\${udpOrder}\`);
  c.resetFaults();

  // 7. Independent crash & restart of backend while frontend remains alive.
  await c.crash("backend");
  const aliveDuringCrash = \`front=\${c.isRunning("frontend")} back=\${c.isRunning("backend")}\`;
  const rCrashed = await sendTcp("frontend", 8080, "while-crashed");
  await c.restart("backend");
  while (st.backendReady.load() < 2) {
    await sleep(1);
  }
  const rRestarted = await sendTcp("frontend", 8080, "after-restart");
  console.log(
    \`lifecycle \${aliveDuringCrash} restarts=\${c.restartCount("backend")} crashed=\${rCrashed} restarted=\${rRestarted}\`,
  );

  await c.stopAll();
  console.log(\`post-stop resolve=\${c.resolve("backend") ?? "none"}\`);
  console.log(\`events=\${c.events().length}\`);
  console.log(c.formatEvents());
}
`,
      );

      const bin = join(dir, "cluster_sim");
      try {
        build(
          cachedSession(),
          file,
          bin,
          false,
          "unwind",
          [],
          hostTarget(),
          false,
          false,
          false,
          true,
        );
      } catch (e) {
        assert(false, `build failed: ${e.message}`);
      }

      // Run twice with seed 42 + FISH_LEAKS=1: must be byte-identical with 0 leaks.
      const r1 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      const r2 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(r1.code === 0, `seed 42 run 1 failed (${r1.code}):\n${r1.err}\n${r1.out}`);
      assert(r2.code === 0, `seed 42 run 2 failed (${r2.code}):\n${r2.err}\n${r2.out}`);
      assert(r1.err === "", `expected 0 leaks on seed 42, got stderr:\n${r1.err}`);
      assert(
        r1.out === r2.out,
        `same seed diverged:\n--- run 1 ---\n${r1.out}\n--- run 2 ---\n${r2.out}`,
      );

      // Verify all functional assertions in seed 42 output.
      assert(
        r1.out.includes("meta enabled=true seed=42"),
        `missing meta line:\n${r1.out}`,
      );
      assert(
        r1.out.includes("dns backend=10.0.0.2 alias=10.0.0.2 resolve=10.0.0.1"),
        `simulated DNS mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes("normal r1=gw(ack:req1#1:gen0) alias=gw(ack:alias:req2#2:gen0) peers=10.0.0.1,10.0.0.1"),
        `outbound source IP or normal request mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes("partitioned rPart=gw(err:EHOSTUNREACH) metric=metric-sent metrics=10.0.0.1:metric:alive"),
        `symmetric partition or isolation mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes("healed rHealed=gw(ack:after-heal#3:gen0)"),
        `heal recovery mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes("directional backGot=0 frontGot=10.0.0.2:from-backend"),
        `directional partition mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes("inflight-dir rev=rev-ok srv=post-heal-ok"),
        `in-flight delayed TCP directional partition regression:\n${r1.out}`,
      );
      assert(
        r1.out.includes("post-stop resolve=none"),
        `expected stopAll() to clear SimCluster host map:\n${r1.out}`,
      );
      assert(
        r1.out.includes("lifecycle front=true back=false restarts=1 crashed=gw(err:ECONNREFUSED) restarted=gw(ack:after-restart#"),
        `crash/restart lifecycle mismatch:\n${r1.out}`,
      );
      assert(
        r1.out.includes(":gen1)"),
        `expected restarted backend to report gen1:\n${r1.out}`,
      );

      // Run with a different seed (99) + FISH_LEAKS=1: 0 leaks, and trace diverges.
      const r99 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "99"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(r99.code === 0, `seed 99 failed (${r99.code}):\n${r99.err}\n${r99.out}`);
      assert(r99.err === "", `expected 0 leaks on seed 99, got stderr:\n${r99.err}`);
      assert(
        r99.out !== r1.out,
        `expected seed 99 trace to diverge from seed 42`,
      );
    } finally {
      removed(dir);
    }
  },
);
