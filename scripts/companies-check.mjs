#!/usr/bin/env node
// End-to-end check of companies sharing a workspace.
//
// Launches three throwaway companies, each from node-template in a folder of its own, with its own
// keys and its own Docker project. Then does, through each company's own app, what their
// administrators would do: swap cards, start a shared workspace, accept the invitation. Nothing
// crosses from one company to another except a card and an invitation, both public.
//
//   npm run images                      build the three images first
//   npm run test:companies              run the check (about five minutes)
//   npm run test:companies -- --keep    leave the three companies running afterwards
//
// It uses ports 4791 to 4793 on this machine.
import { common, msp } from "@hyperledger/fabric-protos";
import { Browser, Company, checker, docker, engineNote, sleep, tokenOf } from "./lib.mjs";

const keep = process.argv.includes("--keep");
const dockerNetwork = "fabric-chat-check";
const checks = checker();
const { check, section, failed } = checks;

const north = new Company({ name: "North Mill", id: "north.example", port: 4791, color: "#1d4ed8", admin: { handle: "nora", name: "Nora Lind", title: "Mill manager" }, dockerNetwork });
const south = new Company({ name: "South & Sons", id: "south.example", port: 4792, color: "#b45309", admin: { handle: "sam", name: "Sam Okoro", title: "Buyer" }, dockerNetwork });
const third = new Company({ name: "Third Coast", id: "third.example", port: 4793, color: "#047857", admin: { handle: "tara", name: "Tara Voss", title: "Shipping" }, dockerNetwork });
const all = [north, south, third];

const at = (channel, scope, conv) => `/api/w/${channel}/conversations/${encodeURIComponent(scope)}/${encodeURIComponent(conv)}`;
const unwrap = (text) => JSON.parse(Buffer.from(text.slice(text.indexOf(":") + 1), "base64url").toString("utf8"));
const wrap = (word, value) => word + Buffer.from(JSON.stringify(value)).toString("base64url");

/** Waits until a company's own app says a workspace is ready for people. Returns the seconds it took, or -1. */
async function ready(browser, channel, seconds = 120) {
  const started = Date.now();
  while (Date.now() - started < seconds * 1000) {
    const view = await browser.get("/api/admin/companies");
    if (view.data?.workspaces.find((w) => w.channel === channel)?.status === "ready") return Math.round((Date.now() - started) / 1000);
    await sleep(2000);
  }
  return -1;
}

/**
 * Waits until a workspace shows among a person's own, as their page would. That is a few seconds
 * after it is ready: the server first puts each of the company's people in its directory.
 */
async function shown(browser, channel, seconds = 90) {
  const started = Date.now();
  let me = await browser.get("/api/me");
  while (!me.data?.workspaces.includes(channel) && Date.now() - started < seconds * 1000) {
    await sleep(1500);
    me = await browser.get("/api/me");
  }
  return me;
}

/**
 * Tries a request until it stops being refused for a reason that passes. Only for what the check
 * itself disturbs: a node it has just stopped, started or restarted. Each second try is noted and
 * listed at the end, so that a refusal a person would have seen is never hidden by the check.
 */
const secondTries = [];
async function eventually(what, send, seconds = 60) {
  const started = Date.now();
  let answer = await send();
  while (answer.status >= 500 && Date.now() - started < seconds * 1000) {
    secondTries.push(`${what}: ${answer.status} ${answer.code}`);
    await sleep(2000);
    answer = await send();
  }
  return answer;
}

/** Waits until something a company's own app answers is so. Returns the seconds it took, or -1. */
async function until(test, seconds = 90) {
  const started = Date.now();
  while (Date.now() - started < seconds * 1000) {
    if (await test().catch(() => false)) return Math.round((Date.now() - started) / 1000);
    await sleep(2000);
  }
  return -1;
}

/**
 * A copy of a person's certificate and key, taken from their company's server while they are still
 * there: what a thief with the run of that server would hold.
 */
function copyOfKey(company, handle) {
  const script = `const fs=require('fs'),c=require('crypto');const lock=Buffer.from(fs.readFileSync('/app-config/wallet.key','utf8').trim(),'hex');const s=JSON.parse(fs.readFileSync('/data/wallet/${handle}/key.enc','utf8'));const d=c.createDecipheriv('aes-256-gcm',lock,Buffer.from(s.iv,'base64'));d.setAAD(Buffer.from('${handle}'));d.setAuthTag(Buffer.from(s.tag,'base64'));console.log(JSON.stringify({cert:fs.readFileSync('/data/wallet/${handle}/cert.pem','utf8'),key:Buffer.concat([d.update(Buffer.from(s.data,'base64')),d.final()]).toString()}))`;
  return { ...JSON.parse(company.compose(["exec", "-T", "app", "node", "-e", script])), msp: company.id };
}

/**
 * Writes with such a copy straight to the ledger, past every app, through the peer of whichever
 * company is given: the person's own, or another one on the same workspace.
 */
function writeWith(copy, through, channel, text, call = "Post") {
  const script = [
    'import * as grpc from "@grpc/grpc-js";',
    'import { connect, hash, signers } from "@hyperledger/fabric-gateway";',
    'import crypto from "node:crypto";',
    'import fs from "node:fs";',
    "const given = JSON.parse(process.env.COPY);",
    'const client = new grpc.Client(given.peer + ":7051", grpc.credentials.createSsl(fs.readFileSync("/app-config/ca-cert.pem")));',
    "const gateway = connect({ client, identity: { mspId: given.msp, credentials: Buffer.from(given.cert) }, signer: signers.newPrivateKeySigner(crypto.createPrivateKey(given.key)), hash: hash.sha256 });",
    "try {",
    '  const contract = gateway.getNetwork(given.channel).getContract("chat");',
    '  if (given.call === "Join") await contract.submitTransaction("Join", JSON.stringify({ name: "A copy of a key", title: "" }));',
    '  else await contract.submitTransaction("Post", "public", JSON.stringify({ convId: "general", text: given.text }));',
    "  console.log(JSON.stringify({ ok: true }));",
    "} catch (err) {",
    "  console.log(JSON.stringify({ ok: false, said: [String(err.message), ...(err.details ?? []).map((d) => d.message)].join(' | ') }));",
    "}",
    "gateway.close();",
    "client.close();",
  ].join("\n");
  const out = through.compose(["exec", "-T", "-e", `COPY=${JSON.stringify({ ...copy, peer: `peer.${through.id}`, channel, text, call })}`, "app", "node", "--input-type=module", "-e", script], { allowFailure: true });
  try {
    return JSON.parse(out.trim().split("\n").pop());
  } catch {
    return { ok: false, said: `unreadable: ${out.slice(-200)}` };
  }
}

/** How many lists of revoked certificates a workspace's first block holds for one company. */
function listsIn(blockBase64, id) {
  const block = common.Block.deserializeBinary(Buffer.from(blockBase64, "base64"));
  const envelope = common.Envelope.deserializeBinary(block.getData().getDataList_asU8()[0]);
  const config = common.ConfigEnvelope.deserializeBinary(common.Payload.deserializeBinary(envelope.getPayload_asU8()).getData_asU8()).getConfig();
  const value = config.getChannelGroup().getGroupsMap().get("Application").getGroupsMap().get(id).getValuesMap().get("MSP").getValue_asU8();
  return msp.FabricMSPConfig.deserializeBinary(msp.MSPConfig.deserializeBinary(value).getConfig_asU8()).getRevocationListList_asU8().length;
}

async function main() {
  const started = Date.now();
  // A copy of the key of someone North removes early on, kept to try on a workspace made much later.
  let robCopy = null;
  for (const company of all) {
    console.log(`Launching ${company.name} (${company.id}) in ${company.dir}`);
    company.launch();
  }
  const nora = await north.firstAdmin("north mill password");
  const sam = await south.firstAdmin("south sons password");
  const tara = await third.firstAdmin("third coast password");
  console.log(`Three companies up after ${Math.round((Date.now() - started) / 1000)} s.`);

  // A member at North, to check what a member may not do.
  const added = await nora.post("/api/admin/people", { handle: "ned", name: "Ned Brandt", title: "Clerk", role: "member" });
  const ned = new Browser(north.base);
  await ned.post(`/api/invites/${tokenOf(added.data.link)}`, { password: "ned keeps the books" });

  section("Cards");
  const noraView = (await nora.get("/api/admin/companies")).data;
  const samView = (await sam.get("/api/admin/companies")).data;
  const taraView = (await tara.get("/api/admin/companies")).data;
  {
    check("an administrator can copy their company's card", noraView?.card.text.startsWith("fabric-chat-card:") && noraView.card.id === "north.example" && /^[0-9a-f]{64}$/.test(noraView.card.fingerprint));
    const card = unwrap(noraView.card.text);
    check("a card holds nothing secret", !JSON.stringify(card).includes("PRIVATE KEY") && Object.keys(card).sort().join() === "ca,cluster,color,fabricChatCard,id,name,orderer,ordererTls,peer", Object.keys(card).join());
    check("a member cannot see it or anything about other companies", (await ned.get("/api/admin/companies")).status === 403 && (await ned.post("/api/admin/cards/check", { text: samView.card.text })).status === 403);
    const seen = await nora.post("/api/admin/cards/check", { text: samView.card.text });
    check("a pasted card shows who it is from, with the fingerprint its owner sees", seen.status === 200 && seen.data.id === "south.example" && seen.data.name === "South & Sons" && seen.data.fingerprint === samView.card.fingerprint && seen.data.known === "new", JSON.stringify(seen.data ?? seen.message));
    const broken = await nora.post("/api/admin/cards/check", { text: `${samView.card.text.slice(0, 60)}\n   ${samView.card.text.slice(60)}` });
    check("a card broken over two lines by a mail program still reads", broken.status === 200 && broken.data.id === "south.example");
    check("their own card is recognised as their own", (await nora.post("/api/admin/cards/check", { text: noraView.card.text })).data?.known === "self");
    const junk = await nora.post("/api/admin/cards/check", { text: "hello" });
    check("something that is not a card is refused in plain words", junk.status === 400 && junk.message.includes("fabric-chat-card:"), junk.message);
    // Every part is there, but the orderer's certificate was not signed under the card's root certificate.
    const lopsided = await nora.post("/api/admin/cards/check", { text: wrap("fabric-chat-card:", { ...unwrap(samView.card.text), ordererTls: unwrap(noraView.card.text).ordererTls }) });
    check("a card that does not add up is refused as soon as it is pasted, and says why", lopsided.status === 409 && lopsided.message.includes("does not add up"), `${lopsided.status} ${lopsided.message}`);
  }

  section("Two companies share a workspace");
  let pair;
  let invitation;
  {
    const own = await nora.post("/api/admin/workspaces", { name: "Just us", cards: [noraView.card.text] });
    check("a workspace cannot be shared with oneself", own.status === 409 && own.message.includes("own"), `${own.status} ${own.message}`);
    const made = await nora.post("/api/admin/workspaces", { name: "North and South", cards: [samView.card.text] });
    pair = made.data?.channel;
    invitation = made.data?.invitation ?? "";
    check("North starts a workspace from South's card and gets an invitation", made.status === 200 && /^ws-[0-9a-f]{10}$/.test(pair) && invitation.startsWith("fabric-chat-invitation:"), `${made.status} ${made.message}`);
    const listed = made.data?.workspaces.find((w) => w.channel === pair);
    check("it waits for South", listed?.status === "waiting" && listed.members.length === 2 && listed.members.some((m) => m.self && m.id === "north.example"), JSON.stringify(listed));
    check("until then nobody at North sees it among their workspaces", !(await nora.get("/api/me")).data.workspaces.includes(pair));
    check("the invitation holds no secret", !Buffer.from(invitation.split(":")[1], "base64url").toString("utf8").includes("PRIVATE KEY"));
    const again = await nora.get(`/api/admin/workspaces/${pair}/invitation`);
    check("North can copy the invitation again later", again.status === 200 && again.data.invitation === invitation);

    const looked = await sam.post("/api/admin/invitations/check", { text: invitation });
    check("South sees who is in it before joining, with fingerprints", looked.status === 200 && looked.data.joined === false && looked.data.members.length === 2 && looked.data.members.find((m) => m.id === "north.example")?.fingerprint === noraView.card.fingerprint && looked.data.members.find((m) => m.self)?.id === "south.example", JSON.stringify(looked.data ?? looked.message));
    const notMine = await tara.post("/api/admin/invitations/check", { text: invitation });
    check("a company that is not in it is told so", notMine.status === 409 && notMine.message.includes("not for Third Coast"), `${notMine.status} ${notMine.message}`);

    // Someone on the way changes where North's peer is said to be. The block no longer matches the cards.
    const bent = unwrap(invitation);
    bent.members = bent.members.map((m) => (m.id === "north.example" ? { ...m, peer: "peer.evil.example:7051" } : m));
    const refused = await sam.post("/api/admin/invitations/accept", { text: wrap("fabric-chat-invitation:", bent) });
    check("an invitation whose cards were changed on the way is refused", refused.status === 409 && refused.message.includes("does not say what the invitation's cards say"), `${refused.status} ${refused.message}`);
    // Someone swaps in Third Coast's certificate under South's name.
    const posed = unwrap(invitation);
    const thirdCard = unwrap(taraView.card.text);
    posed.members = posed.members.map((m) => (m.id === "south.example" ? { ...m, ca: thirdCard.ca, ordererTls: thirdCard.ordererTls } : m));
    const wrongMe = await sam.post("/api/admin/invitations/accept", { text: wrap("fabric-chat-invitation:", posed) });
    check("so is one that describes the invited company wrongly", wrongMe.status === 409, `${wrongMe.status} ${wrongMe.message}`);
    check("after those refusals South is on no shared workspace", (await sam.get("/api/admin/companies")).data.workspaces.length === 0);

    const accepted = await sam.post("/api/admin/invitations/accept", { text: invitation });
    check("South accepts the real invitation", accepted.status === 200 && accepted.data.joined === true && accepted.data.channel === pair, `${accepted.status} ${accepted.message}`);
    const southSeconds = await ready(sam, pair);
    const northSeconds = await ready(nora, pair);
    check(`the rules come into force at both, with nobody clicking again (${southSeconds} s after accepting)`, southSeconds >= 0 && northSeconds >= 0, `south ${southSeconds}, north ${northSeconds}`);
    const twice = await sam.post("/api/admin/invitations/accept", { text: invitation });
    check("accepting the same invitation twice does no harm", twice.status === 200 && (await sam.get("/api/admin/companies")).data.workspaces.length === 1);
  }

  section("People of two companies talk");
  {
    const me = await shown(nora, pair);
    check("the workspace appears for people at North, once they are in its directory", me.data.workspaces.includes(pair) && me.data.workspaces.includes("home"));
    const net = (await nora.get("/api/network")).data;
    const shared = net.workspaces.find((w) => w.channel === pair);
    check("with both companies on it", shared?.orgs.join() === "north.example,south.example" && net.orgs.find((o) => o.code === "south.example")?.name === "South & Sons" && net.orgs.find((o) => o.code === "south.example")?.own === false);
    const made = await nora.post(`/api/w/${pair}/conversations`, { kind: "channel", name: "general", topic: "Both companies", members: [], open: true });
    check("Nora starts #general there, at the first try", made.status === 200 && made.data.conversation.scope === "public", `${made.status} ${made.message}`);
    const said = await nora.post(`${at(pair, "public", "general")}/messages`, { text: "Hello South. Our companies were set up separately." });
    const endorsers = said.data?.receipt.endorsers.map((e) => e.msp).sort().join();
    check("her message is endorsed by both companies' peers", said.status === 200 && endorsers === "north.example,south.example", `${said.status} ${endorsers} ${said.message}`);

    await shown(sam, pair);
    const read = await sam.get(`${at(pair, "public", "general")}/messages`);
    check("Sam reads it through South's own peer", read.status === 200 && read.data.messages.some((m) => m.author === "nora@north.example" && m.text.startsWith("Hello South")), `${read.status} ${read.message}`);
    const reply = await sam.post(`${at(pair, "public", "general")}/messages`, { text: "Hello North. All that crossed was a card each and one block." });
    const back = await nora.get(`${at(pair, "public", "general")}/messages`);
    check("and Nora reads his reply through North's", reply.status === 200 && back.data.messages.some((m) => m.author === "sam@south.example"));
    const people = (await nora.get(`/api/w/${pair}/overview`)).data.people.map((p) => p.id).sort();
    check("the workspace's directory lists people of both companies", people.includes("nora@north.example") && people.includes("sam@south.example"), people.join());
    const notHis = await sam.patch(`${at(pair, "public", "general")}/messages/${said.data.message.id}`, { text: "Rewritten at South" });
    check("nobody can edit a message from the other company", notHis.status === 403 && notHis.code === "CHAT_NOT_AUTHOR");

    const held = await nora.get(`${at(pair, "public", "general")}/messages/${said.data.message.id}/holdings`);
    const mine = held.data?.holdings.find((h) => h.org === "north.example");
    const theirs = held.data?.holdings.find((h) => h.org === "south.example");
    check("North's app asks North's peer what it holds, and does not claim to have asked South's", mine?.asked === true && mine.held === true && mine.matches === true && theirs?.asked === false && theirs.held === true, JSON.stringify(held.data?.holdings));

    await shown(ned, pair);
    const inside = await nora.post(`/api/w/${pair}/conversations`, { kind: "channel", name: "mill-floor", topic: "North only", members: ["ned@north.example"], open: false });
    const scope = inside.data?.conversation.scope;
    check("a channel of North's people only stays in North's own store", inside.status === 200 && scope === "_implicit_org_north.example", `${inside.status} ${scope} ${inside.message}`);
    const secret = await nora.post(`${at(pair, scope, inside.data.conversation.id)}/messages`, { text: "Our floor price is 41." });
    check("only North's peer endorses a message there", secret.status === 200 && secret.data.receipt.endorsers.map((e) => e.msp).join() === "north.example", JSON.stringify(secret.data?.receipt.endorsers ?? secret.message));
    const southList = (await sam.get(`/api/w/${pair}/overview`)).data.conversations.map((c) => c.name);
    const southRead = await sam.get(`${at(pair, scope, inside.data.conversation.id)}/messages`);
    check("South neither lists it nor can open it", !southList.includes("mill-floor") && southRead.status === 403, `${southList.join()} ${southRead.status} ${southRead.code}`);
    const both = await nora.post(`/api/w/${pair}/conversations`, { kind: "dm", members: ["sam@south.example"] });
    check("a direct message across the two companies is kept by both", both.status === 200 && both.data.scope.kind === "public", `${both.status} ${both.message}`);

    check("Third Coast cannot tell the workspace exists", !(await tara.get("/api/me")).data.workspaces.includes(pair) && (await tara.get(`/api/w/${pair}/overview`)).status === 404);
    check("South still cannot see into North's own workspace", (await sam.get("/api/network")).data.workspaces.filter((w) => w.orgs.includes("north.example")).length === 1);
  }

  section("Three companies share a workspace");
  let trio;
  {
    const made = await nora.post("/api/admin/workspaces", { name: "All three", cards: [samView.card.text, taraView.card.text] });
    trio = made.data?.channel;
    check("North starts a workspace with South and Third Coast", made.status === 200 && made.data.workspaces.find((w) => w.channel === trio)?.members.length === 3, `${made.status} ${made.message}`);
    const one = await sam.post("/api/admin/invitations/accept", { text: made.data.invitation });
    const twoOfThree = await ready(sam, trio);
    check(`with two of the three joined, the workspace is already usable (${twoOfThree} s)`, one.status === 200 && twoOfThree >= 0 && (await ready(nora, trio)) >= 0, `${one.status} ${one.message}`);
    await shown(nora, trio);
    await shown(sam, trio);
    const early = await nora.post(`/api/w/${trio}/conversations`, { kind: "channel", name: "general", topic: "Everyone", members: [], open: true });
    const before = await nora.post(`${at(trio, "public", "general")}/messages`, { text: "Said before Third Coast arrived." });
    check("and takes messages", early.status === 200 && before.status === 200, `${early.status} ${early.message} ${before.status} ${before.message}`);
    // Third Coast's orderer is running and is named in the workspace's rules, but is not on the
    // channel yet. A peer that hands it a message is turned away, which happens about one time in
    // three. Nobody writing should notice: twelve in a row, each sent once.
    const row = [];
    for (let i = 1; i <= 6; i++) {
      row.push(await nora.post(`${at(trio, "public", "general")}/messages`, { text: `North, while waiting for Third Coast, ${i}` }));
      row.push(await sam.post(`${at(trio, "public", "general")}/messages`, { text: `South, while waiting for Third Coast, ${i}` }));
    }
    const taken = row.filter((sent) => sent.status === 200);
    const offeredAgain = [early, before, ...taken].filter((sent) => sent.data?.receipt?.offers > 1).length;
    check(
      `every message is taken while the third company has not answered (${taken.length} of ${row.length}; the server offered ${offeredAgain} of them to the orderers a second time)`,
      taken.length === row.length,
      [...new Set(row.filter((sent) => sent.status !== 200).map((sent) => `${sent.status} ${sent.code}`))].join(", "),
    );

    const late = await tara.post("/api/admin/invitations/accept", { text: made.data.invitation });
    const lateSeconds = await ready(tara, trio);
    check(`the third company joins later and catches up (${lateSeconds} s)`, late.status === 200 && lateSeconds >= 0, `${late.status} ${late.message}`);
    await shown(tara, trio);
    const caught = await tara.get(`${at(trio, "public", "general")}/messages`);
    check("it reads what was said before it arrived", caught.status === 200 && caught.data.messages.some((m) => m.text === "Said before Third Coast arrived."), `${caught.status} ${caught.message}`);
    const said = await tara.post(`${at(trio, "public", "general")}/messages`, { text: "Third Coast is here." });
    const heard = await sam.get(`${at(trio, "public", "general")}/messages`);
    check("and all three talk", said.status === 200 && heard.data?.messages.some((m) => m.author === "tara@third.example"), `${said.status} ${said.message}`);
    check("each company sees its own two workspaces and the shared ones it is on", (await tara.get("/api/me")).data.workspaces.sort().join() === ["home", trio].sort().join() && (await sam.get("/api/me")).data.workspaces.length === 3);
  }

  section("One company is away");
  {
    south.compose(["stop", "peer", "orderer"]);
    await sleep(3000);
    const blocked = await nora.post(`${at(pair, "public", "general")}/messages`, { text: "Is anyone there?" });
    check("a workspace of two refuses messages while one company's node is off", blocked.status === 503 && ["LEDGER_NO_ENDORSERS", "LEDGER_NO_ORDERERS", "LEDGER_DOWN"].includes(blocked.code), `${blocked.status} ${blocked.code}`);
    const home = await nora.post(`${at("home", "public", "general")}/messages`, { text: "North's own workspace carries on." });
    check("North's own workspace is not affected", home.status === 200, `${home.status} ${home.message}`);
    const two = await eventually("three companies, one node just stopped", () => nora.post(`${at(trio, "public", "general")}/messages`, { text: "Two of three are enough." }), 90);
    check("a workspace of three carries on with two", two.status === 200, `${two.status} ${two.code} ${two.message}`);
    south.compose(["start", "peer", "orderer"]);
    const back = await eventually("two companies, one node just started again", () => nora.post(`${at(pair, "public", "general")}/messages`, { text: "Welcome back." }), 120);
    check("when the node returns, the workspace of two takes messages again", back.status === 200, `${back.status} ${back.code} ${back.message}`);
    const caught = await eventually("reading at the company whose node just started again", () => sam.get(`${at(trio, "public", "general")}/messages`), 60);
    check("and the returning company has what it missed", caught.data?.messages.some((m) => m.text === "Two of three are enough."), `${caught.status}`);
  }

  section("After a restart");
  {
    north.compose(["restart", "agent", "app"]);
    await north.answering();
    await sleep(3000);
    const view = await nora.get("/api/admin/companies");
    check("North still lists both shared workspaces as ready", view.status === 200 && view.data.workspaces.length === 2 && view.data.workspaces.every((w) => w.status === "ready"), JSON.stringify(view.data?.workspaces.map((w) => w.status)));
    const said = await eventually("just after the app restarted", () => nora.post(`${at(pair, "public", "general")}/messages`, { text: "Still here after a restart." }));
    check("and people carry on talking", said.status === 200, `${said.status} ${said.message}`);
  }

  const companiesOf = async (browser, channel) => (await browser.get("/api/admin/companies")).data?.workspaces.find((w) => w.channel === channel);
  const proposalsAt = (channel) => `/api/admin/workspaces/${channel}/proposals`;

  section("A company joins a workspace that already exists");
  {
    const rules = await companiesOf(nora, pair);
    check("the workspace runs rules 2, which can change who is on it", rules?.rules === 2 && rules.move === null, JSON.stringify({ rules: rules?.rules, move: rules?.move }));
    check("a member cannot propose anything", (await ned.post(proposalsAt(pair), { kind: "add", text: taraView.card.text })).status === 403);
    const proposed = await nora.post(proposalsAt(pair), { kind: "add", text: taraView.card.text });
    const first = proposed.data?.proposal;
    check("North proposes adding Third Coast, with its card", proposed.status === 200 && first.status === "open" && first.company.id === "third.example" && first.approvals.length === 1 && first.approvals[0].id === "north.example" && first.needed === 2 && proposed.data.submitted === false, `${proposed.status} ${proposed.code} ${proposed.message} ${JSON.stringify(first ?? {})}`);
    const twice = await sam.post(proposalsAt(pair), { kind: "add", text: taraView.card.text });
    check("one proposal about a company at a time", twice.status === 409 && twice.code === "ALREADY_PROPOSED", `${twice.status} ${twice.code}`);
    check("Third Coast still cannot tell the workspace exists", (await tara.get(proposalsAt(pair))).status === 404);
    const seen = (await sam.get(proposalsAt(pair))).data?.proposals.find((p) => p.id === first?.id);
    check("South sees the proposal in its own app, with the fingerprint of Third Coast's card", seen?.status === "open" && seen.mine === false && seen.company.fingerprint === taraView.card.fingerprint && seen.by === "nora@north.example", JSON.stringify(seen ?? {}));
    check("until South agrees, nothing has changed", (await companiesOf(nora, pair))?.members.length === 2);

    const agreed = await sam.post(`${proposalsAt(pair)}/${first?.id}/approve`);
    check("South agrees: its node checks the change, signs it, and hands it to the orderers", agreed.status === 200 && agreed.data.submitted === true && agreed.data.proposal.status === "done" && agreed.data.proposal.approvals.length === 2, `${agreed.status} ${agreed.code} ${agreed.message}`);
    const listed = Math.max(await until(async () => (await companiesOf(nora, pair))?.members.length === 3), await until(async () => (await companiesOf(sam, pair))?.members.length === 3));
    check(`both companies' nodes read the new company from the workspace's rules (${listed} s)`, listed >= 0);

    const fresh = await nora.get(`/api/admin/workspaces/${pair}/invitation`);
    const opened = fresh.data ? unwrap(fresh.data.invitation) : {};
    check("the invitation now carries the workspace's rules as they stand, and three cards", fresh.status === 200 && fresh.data.invitation !== invitation && opened.members?.length === 3 && typeof opened.config === "string" && opened.config.length > 1000, `${fresh.status} ${fresh.message}`);
    const bent = { ...opened, members: opened.members?.map((m) => (m.id === "south.example" ? { ...m, peer: "peer.evil.example:7051" } : m)) };
    const refused = await tara.post("/api/admin/invitations/accept", { text: wrap("fabric-chat-invitation:", bent) });
    check("Third Coast's node refuses one whose cards do not match those rules", refused.status === 409 && refused.message.includes("do not say what the invitation's cards say"), `${refused.status} ${refused.message}`);
    const looked = await tara.post("/api/admin/invitations/check", { text: fresh.data?.invitation ?? "" });
    check("it sees who is in the real one before joining", looked.status === 200 && looked.data.members.length === 3 && looked.data.members.find((m) => m.self)?.id === "third.example", `${looked.status} ${looked.message}`);
    const joined = await tara.post("/api/admin/invitations/accept", { text: fresh.data?.invitation ?? "" });
    const seconds = await ready(tara, pair, 180);
    check(`Third Coast accepts and its node catches up with the whole workspace (${seconds} s)`, joined.status === 200 && seconds >= 0, `${joined.status} ${joined.message}`);
    await shown(tara, pair, 120);
    const history = await tara.get(`${at(pair, "public", "general")}/messages`);
    check("its people read everything said in the open channels before it was added", history.status === 200 && history.data.messages.some((m) => m.text.startsWith("Hello South")) && history.data.messages.some((m) => m.text === "Still here after a restart."), `${history.status} ${history.message}`);
    const inner = (await tara.get(`/api/w/${pair}/overview`)).data?.conversations.map((c) => c.name) ?? [];
    check("but not what North kept to itself", !inner.includes("mill-floor"), inner.join());
    const said = await eventually("a company just joined", () => tara.post(`${at(pair, "public", "general")}/messages`, { text: "Third Coast joined later." }), 90);
    const heard = await until(async () => (await sam.get(`${at(pair, "public", "general")}/messages`)).data?.messages.some((m) => m.text === "Third Coast joined later."), 60);
    check("and all three talk there", said.status === 200 && heard >= 0, `${said.status} ${said.code} ${said.message}`);
    const net = (await nora.get("/api/network")).data;
    check("North's people see three companies on it", net.workspaces.find((w) => w.channel === pair)?.orgs.join() === "north.example,south.example,third.example", JSON.stringify(net.workspaces.find((w) => w.channel === pair)?.orgs));
  }

  section("A removed person is refused by every company's node");
  {
    const added = await nora.post("/api/admin/people", { handle: "rob", name: "Rob Ek", title: "Temp", role: "member" });
    const rob = new Browser(north.base);
    await rob.post(`/api/invites/${tokenOf(added.data?.link ?? "http://x/?invite=none")}`, { password: "rob chose this one" });
    await shown(rob, trio, 120);
    const wrote = await rob.post(`${at(trio, "public", "general")}/messages`, { text: "Rob was here." });
    const copy = copyOfKey(north, "rob");
    robCopy = copy;
    const before = writeWith(copy, south, trio, "Written with a copy of Rob's key, through South's node, while he is here.");
    check("while he is at North, a copy of his key can write through another company's node", wrote.status === 200 && before.ok === true, `${wrote.status} ${wrote.message} ${before.said ?? ""}`);

    const started = Date.now();
    const removed = await nora.del("/api/admin/people/rob");
    const took = ((Date.now() - started) / 1000).toFixed(1);
    const held = removed.data?.revocations.workspaces ?? [];
    check(`North removes him, and every workspace North is on is told (${took} s)`, removed.status === 200 && removed.data.unfinished === null && held.length === 3 && held.every((w) => w.refusing), `${removed.status} ${removed.message} ${removed.data?.unfinished ?? ""} ${JSON.stringify(held)}`);
    check("each shared workspace's directory says he left", [pair, trio, "home"].every((channel) => removed.data?.person.removed?.marked.includes(channel)), JSON.stringify(removed.data?.person.removed));
    const atSouth = writeWith(copy, south, trio, "Written with a copy of Rob's key, through South's node, after he was removed.");
    const atThird = writeWith(copy, third, pair, "Written with a copy of Rob's key, through Third Coast's node, after he was removed.");
    check("South's node now refuses the copy of his key", atSouth.ok === false && /revoked|access denied|creator|not valid/i.test(atSouth.said ?? ""), atSouth.said);
    check("and so does Third Coast's, on the other workspace", atThird.ok === false && /revoked|access denied|creator|not valid/i.test(atThird.said ?? ""), atThird.said);
    const entry = (await sam.get(`/api/w/${trio}/overview`)).data?.people.find((p) => p.id === "rob@north.example");
    check("South's people see that he left, and can no longer add him to a conversation", !!entry?.leftAt && (await sam.post(`/api/w/${trio}/conversations`, { kind: "channel", name: "with-rob", topic: "", members: ["rob@north.example"] })).code === "CHAT_LEFT", JSON.stringify(entry ?? {}));
    const texts = (await sam.get(`${at(trio, "public", "general")}/messages`)).data?.messages.map((m) => m.text) ?? [];
    check("what he wrote stays", texts.includes("Rob was here.") && !texts.some((text) => text.includes("after he was removed")));
    const carries = await eventually("after a change to the workspace's rules", () => nora.post(`${at(trio, "public", "general")}/messages`, { text: "Everyone else carries on." }));
    check("and everyone else carries on", carries.status === 200, `${carries.status} ${carries.message}`);
  }

  section("A proposal is withdrawn");
  {
    const proposed = await sam.post(proposalsAt(trio), { kind: "remove", company: "third.example" });
    const id = proposed.data?.proposal.id;
    const notTheirs = await nora.post(`${proposalsAt(trio)}/${id}/withdraw`);
    check("only the company that made a proposal can withdraw it", proposed.status === 200 && notTheirs.status === 403 && notTheirs.code === "CHAT_NOT_YOURS", `${proposed.status} ${proposed.message} ${notTheirs.status} ${notTheirs.code}`);
    const withdrawn = await sam.post(`${proposalsAt(trio)}/${id}/withdraw`);
    check("South withdraws its proposal to remove Third Coast", withdrawn.status === 200 && withdrawn.data.proposal.status === "withdrawn", `${withdrawn.status} ${withdrawn.code} ${withdrawn.message}`);
    const late = await nora.post(`${proposalsAt(trio)}/${id}/approve`);
    const seen = (await tara.get(proposalsAt(trio))).data?.proposals.find((p) => p.id === id);
    check("nobody can agree to it afterwards, every company sees it as withdrawn, and nothing changed", late.status === 410 && late.code === "CLOSED" && seen?.status === "withdrawn" && (await companiesOf(nora, trio))?.members.length === 3, `${late.status} ${late.code} ${seen?.status}`);
  }

  section("A company leaves a workspace");
  {
    const proposed = await tara.post(proposalsAt(trio), { kind: "remove", company: "third.example" });
    check("Third Coast proposes leaving the workspace of three", proposed.status === 200 && proposed.data.proposal.status === "open" && proposed.data.proposal.company.self === true && proposed.data.proposal.needed === 2, `${proposed.status} ${proposed.code} ${proposed.message}`);
    const agreed = await nora.post(`${proposalsAt(trio)}/${proposed.data?.proposal.id}/approve`);
    check("North agrees, which makes two of three, and it takes effect", agreed.status === 200 && agreed.data.submitted === true, `${agreed.status} ${agreed.code} ${agreed.message}`);
    const gone = await until(async () => !(await tara.get("/api/me")).data?.workspaces.includes(trio), 150);
    check(`the workspace disappears for Third Coast's people (${gone} s)`, gone >= 0 && (await tara.get(`/api/w/${trio}/overview`)).status === 404);
    check("its administrator sees that the company left", (await companiesOf(tara, trio))?.status === "left", JSON.stringify(await companiesOf(tara, trio)));
    const two = await until(async () => (await companiesOf(nora, trio))?.members.length === 2 && (await companiesOf(sam, trio))?.members.length === 2);
    check(`North and South see two companies on it (${two} s)`, two >= 0);
    const said = await eventually("a company just left", () => nora.post(`${at(trio, "public", "general")}/messages`, { text: "Two of us now." }), 90);
    const endorsers = said.data?.receipt.endorsers.map((e) => e.msp).sort().join();
    const heard = await until(async () => (await sam.get(`${at(trio, "public", "general")}/messages`)).data?.messages.some((m) => m.text === "Two of us now."), 60);
    check("and carry on talking there, the two of them", said.status === 200 && endorsers === "north.example,south.example" && heard >= 0, `${said.status} ${said.code} ${endorsers}`);
    check("Third Coast is still on the other workspace", (await tara.get("/api/me")).data?.workspaces.includes(pair));
  }

  section("The others remove a company");
  {
    const proposed = await sam.post(proposalsAt(pair), { kind: "remove", company: "third.example" });
    const mine = (await tara.get(proposalsAt(pair))).data?.proposals.find((p) => p.id === proposed.data?.proposal.id);
    check("South proposes removing Third Coast, which sees the proposal too", proposed.status === 200 && mine?.status === "open" && mine.company.self === true, `${proposed.status} ${proposed.code} ${proposed.message}`);
    const agreed = await nora.post(`${proposalsAt(pair)}/${proposed.data?.proposal.id}/approve`);
    check("North agrees, and two of three is enough without Third Coast's consent", agreed.status === 200 && agreed.data.submitted === true, `${agreed.status} ${agreed.code} ${agreed.message}`);
    const gone = await until(async () => !(await tara.get("/api/me")).data?.workspaces.includes(pair), 150);
    check(`the workspace disappears for Third Coast (${gone} s)`, gone >= 0);
    const said = await eventually("a company was just removed", () => sam.post(`${at(pair, "public", "general")}/messages`, { text: "Back to two." }), 90);
    check("and the two that remain carry on", said.status === 200, `${said.status} ${said.code} ${said.message}`);
    check("Third Coast's own workspace is untouched", (await tara.post(`${at("home", "public", "general")}/messages`, { text: "Home is still here." })).status === 200);
    // Its peer still holds a copy of both workspaces. Nothing may bring them back by itself.
    await sleep(20000);
    const stays = await Promise.all([trio, pair].map((channel) => companiesOf(tara, channel)));
    check("some time later Third Coast is still off both workspaces", stays.every((w) => w?.status === "left") && (await tara.get("/api/me")).data?.workspaces.join() === "home", JSON.stringify(stays.map((w) => w?.status)));
  }

  section("A person is removed while another company's node is away");
  {
    // Both shared workspaces are down to North and South by now, so with South's node off neither can order a block.
    const added = await nora.post("/api/admin/people", { handle: "ada", name: "Ada Berg", title: "Temp", role: "member" });
    const ada = new Browser(north.base);
    await ada.post(`/api/invites/${tokenOf(added.data?.link ?? "http://x/?invite=none")}`, { password: "ada chose this one" });
    await shown(ada, pair, 120);
    const wrote = await eventually("after a change to the workspace's rules", () => ada.post(`${at(pair, "public", "general")}/messages`, { text: "Ada was here." }), 60);
    const copy = copyOfKey(north, "ada");
    south.compose(["stop", "peer", "orderer"]);
    await sleep(3000);

    const started = Date.now();
    const removed = await nora.del("/api/admin/people/ada");
    const took = ((Date.now() - started) / 1000).toFixed(1);
    const held = removed.data?.revocations.workspaces ?? [];
    const behind = held.filter((w) => !w.refusing).map((w) => w.channel).sort().join();
    check(
      `North removes her all the same (${took} s), and is told that one step is still to do`,
      wrote.status === 200 && removed.status === 200 && removed.data.person.state === "removed" && typeof removed.data.unfinished === "string" && removed.data.unfinished.length > 0,
      `${wrote.status} ${removed.status} ${removed.message} ${JSON.stringify(removed.data?.unfinished ?? null)}`,
    );
    check("its own workspace is told at once, and the two shared ones are listed as still to be told", held.find((w) => w.channel === "home")?.refusing === true && behind === [pair, trio].sort().join(), JSON.stringify(held));
    const signIn = await new Browser(north.base).post("/api/session", { handle: "ada", password: "ada chose this one" });
    check("she is locked out at once: her session is over, and her password is refused", (await ada.get("/api/me")).status === 401 && signIn.status === 401, `${signIn.status} ${signIn.code}`);
    const files = north.compose(["exec", "-T", "app", "ls", "/data/wallet/ada"]).trim().split(/\s+/).join(",");
    check("her certificate is revoked at North's authority and her key destroyed, without waiting for anyone", removed.data?.person.removed?.revoked === true && files === "cert.pem", `${JSON.stringify(removed.data?.person.removed)} ${files}`);

    south.compose(["start", "peer", "orderer"]);
    const told = await until(async () => (await nora.get("/api/admin/people")).data?.revocations.workspaces.every((w) => w.refusing), 240);
    check(`when the node returns, North's server finishes by itself: every workspace is told (${told} s)`, told >= 0, JSON.stringify((await nora.get("/api/admin/people")).data?.revocations));
    const marked = await until(async () => {
      const entry = (await nora.get("/api/admin/people")).data?.people.find((p) => p.handle === "ada");
      return [pair, trio, "home"].every((channel) => entry?.removed?.marked.includes(channel));
    }, 240);
    check(`and each workspace's directory says she left (${marked} s)`, marked >= 0);
    const atSouth = writeWith(copy, south, pair, "Written with a copy of Ada's key, through South's node, after she was removed.");
    check("South's node refuses a copy of her key", atSouth.ok === false && /revoked|access denied|creator|not valid/i.test(atSouth.said ?? ""), atSouth.said);
    const carries = await eventually("two companies, one node just started again", () => nora.post(`${at(pair, "public", "general")}/messages`, { text: "Everyone is told." }), 120);
    const texts = (await sam.get(`${at(pair, "public", "general")}/messages`)).data?.messages.map((m) => m.text) ?? [];
    check("what she wrote stays, nothing was written with her key, and the workspace carries on", carries.status === 200 && texts.includes("Ada was here.") && !texts.some((text) => text.includes("after she was removed")), `${carries.status} ${carries.code}`);
  }

  section("A company is taken back, and someone it removed in the meantime stays out");
  {
    const added = await tara.post("/api/admin/people", { handle: "tim", name: "Tim Ayers", title: "Temp", role: "member" });
    const tim = new Browser(third.base);
    await tim.post(`/api/invites/${tokenOf(added.data?.link ?? "http://x/?invite=none")}`, { password: "tim chose this one" });
    const copy = copyOfKey(third, "tim");
    const removed = await tara.del("/api/admin/people/tim");
    check("Third Coast removes a person while it is on no shared workspace", removed.status === 200 && removed.data.unfinished === null && removed.data.person.removed?.revoked === true, `${removed.status} ${removed.message} ${removed.data?.unfinished ?? ""}`);
    const card = (await tara.get("/api/admin/companies")).data.card.text;
    check("its card now carries its list of revoked certificates", String(unwrap(card).revoked ?? "").includes("BEGIN X509 CRL") && !String(unwrap(taraView.card.text).revoked ?? "").includes("CRL"));
    const forged = { ...unwrap(card), revoked: unwrap((await nora.get("/api/admin/companies")).data.card.text).revoked };
    const bent = await sam.post(proposalsAt(pair), { kind: "add", text: wrap("fabric-chat-card:", forged) });
    check("a card whose list was signed by another company's authority is refused", bent.status >= 400 && bent.message.includes("list of revoked certificates"), `${bent.status} ${bent.message}`);
    // The same for a card whose orderer certificate was not signed under its root certificate, sent past the page.
    const northCard = unwrap((await nora.get("/api/admin/companies")).data.card.text);
    const broken = await sam.post("/api/admin/workspaces", { name: "With a broken card", cards: [wrap("fabric-chat-card:", { ...unwrap(card), ordererTls: northCard.ordererTls })] });
    const still = await sam.get(`/api/admin/workspaces/${pair}/invitation`);
    check("so is a card that does not add up, and neither attempt costs South's node the cards it holds", broken.status >= 400 && broken.message.includes("does not add up") && still.status === 200, `${broken.status} ${broken.message} | ${still.status} ${still.message}`);

    const proposed = await sam.post(proposalsAt(pair), { kind: "add", text: card });
    const agreed = await nora.post(`${proposalsAt(pair)}/${proposed.data?.proposal.id}/approve`);
    const three = await until(async () => (await companiesOf(nora, pair))?.members.length === 3);
    check(`South and North take Third Coast back (${three} s)`, proposed.status === 200 && agreed.status === 200 && agreed.data.submitted === true && three >= 0, `${proposed.status} ${proposed.message} ${agreed.status} ${agreed.message}`);
    // Third Coast has not accepted yet. Its node is not on the workspace and cannot have told it anything.
    const early = writeWith(copy, south, pair, "", "Join");
    check("before Third Coast has even accepted, South's node refuses the person it removed", early.ok === false && /revoked|access denied|creator|not valid/i.test(early.said ?? ""), early.said ?? "the copy of the key was accepted");

    const fresh = await nora.get(`/api/admin/workspaces/${pair}/invitation`);
    const looked = await tara.post("/api/admin/invitations/check", { text: fresh.data?.invitation ?? "" });
    check("Third Coast's node does not take itself to be on the workspace still", looked.status === 200 && looked.data.joined === false, `${looked.status} ${looked.message} joined: ${looked.data?.joined}`);
    const joined = await tara.post("/api/admin/invitations/accept", { text: fresh.data?.invitation ?? "" });
    const seconds = await ready(tara, pair, 300);
    check(`it accepts, and its node reads on from where it stopped (${seconds} s)`, joined.status === 200 && seconds >= 0, `${joined.status} ${joined.message}`);
    await shown(tara, pair, 120);
    const texts = (await tara.get(`${at(pair, "public", "general")}/messages`)).data?.messages.map((m) => m.text) ?? [];
    check("its people read what was said while it was away", texts.includes("Back to two.") && texts.includes("Everyone is told."), texts.slice(-3).join(" | "));
    const said = await eventually("a company just joined again", () => tara.post(`${at(pair, "public", "general")}/messages`, { text: "Third Coast is back." }), 120);
    const heard = await until(async () => (await sam.get(`${at(pair, "public", "general")}/messages`)).data?.messages.some((m) => m.text === "Third Coast is back."), 60);
    check("and are heard by the others", said.status === 200 && heard >= 0, `${said.status} ${said.code} ${said.message}`);
  }

  section("A workspace made after a removal refuses the removed person from its first block");
  {
    const northCard = (await nora.get("/api/admin/companies")).data.card.text;
    const made = await sam.post("/api/admin/workspaces", { name: "Made later", cards: [northCard] });
    const later = made.data?.channel;
    const first = made.data ? unwrap(made.data.invitation) : {};
    check("its first block already holds North's list of revoked certificates, and none for South, which has revoked nobody", made.status === 200 && listsIn(first.block, "north.example") === 1 && listsIn(first.block, "south.example") === 0, `${made.status} ${made.message}`);
    const joined = await nora.post("/api/admin/invitations/accept", { text: made.data?.invitation ?? "" });
    const seconds = Math.max(await ready(nora, later, 180), await ready(sam, later, 180));
    check(`North accepts, and the workspace is ready at both (${seconds} s)`, joined.status === 200 && seconds >= 0, `${joined.status} ${joined.message}`);
    const late = writeWith(robCopy, south, later, "", "Join");
    check("a copy of the key of someone North removed long before cannot even join its directory", late.ok === false && /revoked|access denied|creator|not valid/i.test(late.said ?? ""), late.said ?? "the copy of the key was accepted");
    await shown(nora, later, 120);
    const made2 = await eventually("a workspace just became ready", () => nora.post(`/api/w/${later}/conversations`, { kind: "channel", name: "general", topic: "Both", members: [], open: true }), 60);
    const said = await eventually("a workspace just became ready", () => nora.post(`${at(later, "public", "general")}/messages`, { text: "A workspace made later." }), 60);
    check("and North's people talk there", made2.status === 200 && said.status === 200, `${made2.status} ${made2.message} ${said.status} ${said.message}`);
  }

  console.log(`\n${checks.passed} checks passed, ${failed.length} failed. The whole run took ${Math.round((Date.now() - started) / 1000)} s.`);
  if (engineNote()) console.log(engineNote());
  for (const name of failed) console.log(`  failed: ${name}`);
  console.log(secondTries.length ? `Asked a second time, after the check itself stopped or started a node:\n${secondTries.map((line) => `  ${line}`).join("\n")}` : "Nothing had to be asked a second time, not even after a node was stopped or started.");
}

let problem = null;
try {
  await main();
} catch (err) {
  problem = err;
  console.error(`\nThe check stopped: ${err instanceof Error ? err.message : err}`);
  for (const company of all) {
    console.error(`--- ${company.name}: agent\n${company.compose(["logs", "--no-log-prefix", "--tail", "12", "agent"], { allowFailure: true })}`);
    console.error(`--- ${company.name}: app\n${company.compose(["logs", "--no-log-prefix", "--tail", "12", "app"], { allowFailure: true })}`);
  }
}
if (keep) {
  console.log(`\nLeft running: ${all.map((c) => `${c.name} at ${c.base} (${c.dir})`).join(", ")}.`);
} else {
  for (const company of all) company.remove();
  docker(["network", "rm", dockerNetwork], { allowFailure: true });
  console.log("The three throwaway companies are removed.");
}
process.exit(problem || failed.length ? 1 : 0);
