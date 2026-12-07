# Fabric Chat for many companies: a simple guide

The sandbox runs three made-up companies on one laptop. This guide is about the real thing: each company runs its own copy on its own server, adds its own people, and connects to other companies when it wants to talk to them.

![Each company runs its own chat app and node; workspaces are shared only by the companies in them](many-overview.svg)

## The idea

- **Each company runs one small server.** On it are the chat app its people sign in to, and a node: a certificate authority, a peer, an orderer and the chat's rules.
- **A company's own chat is a workspace only it is on.** Nobody else holds a copy, and it works whether or not anyone else's server is running.
- **Talking to another company means sharing a workspace with it.** A shared workspace is one ledger, held by exactly the companies in it. A company that is not in it cannot tell that it exists.
- **There is no central server and nobody to ask for permission.** Two companies connect by swapping public "cards" and agreeing on the same rules.

In Fabric's own words: a company is an organisation, a workspace is a channel, and the rules are chaincode. Fabric 2.5 has no network-wide object to join, only channels, which is why no operator is needed.

## Where it stands

| Step | What it gives | Status |
| --- | --- | --- |
| 1. One company, properly | A company launches on its own server and its people sign in | **Built**, and tested on 12 November 2026 |
| 2. Connect two | Two or more companies share a workspace from inside the app | **Built**, and tested on 13 November 2026, on one machine |
| 3. Two real servers | The same over the internet, with HTTPS and backups | **Built**, and tested on 13 November 2026 on a stand-in for two servers. Not yet run on two real ones |
| 4. Living with it | Removing a person, new versions of the rules, a company joining a workspace that exists, a company leaving | **Built**, and tested on 14 November 2026, between companies on one machine |
| 5. Hardening | Keys off the server, monitoring, an outside review | Not started |

## What was tested for this guide

Each line below was run between 12 and 14 November 2026. The first five were run in a throwaway copy of the project, with the scripts in [lab/](lab/). The next six test step 1 as it is built, the nine after them step 2, the twelve after those step 3, and the last fourteen step 4. Step 3 was tested on a stand-in for the internet, described under the table, apart from two lines that ran on GitHub's own machines.

| Claim | What was run | Result |
| --- | --- | --- |
| A company can launch alone | A `network.json` naming one company, Dune Freight, then `npm run net:up` | Up in 15 seconds: its own certificate authority, peer, orderer and rules, a home workspace and two people |
| The sandbox app already works as one company's chat | The app started against that one-company network | Dana created #general and posted; her colleague Dev read it |
| A home workspace needs nobody else | Every other company's peer and orderer stopped | Aster's own workspace kept taking messages. The shared one refused them until the others came back |
| Two companies set up separately can connect | Aster and Dune, each with its own folder, its own keys and its own Docker project | Connected in about 20 seconds. 18 public files and one block crossed between them, and no private key. Alice and Dana read each other's messages, each through their own company's node |
| A two-company workspace needs both companies | Birch's peer stopped, then its orderer | Posts were refused each time and went through again once the node was back |
| A company launches from the template with only Docker | An empty folder holding the template's three files, then `./chat up` | Up in 24 to 30 seconds with the images already on the machine: a root key made there, certificates from the company's own authority, a home workspace, and a one-time link for the first administrator |
| People sign in for real | `npm run test:company`: 86 checks against a throwaway company, over HTTP | All passed. A visitor learns the company's name and nothing else. An administrator adds people, each chooses their own password from a one-time link, and a member cannot do what an administrator can |
| A company's ID can be a domain name | The company `check.example`, with people such as `dana@check.example` | Open and members-only conversations both work. A deleted members-only message is purged from the node |
| The app comes back as it was | The app restarted, then every container removed and started again | People stayed signed in, and every message and account was still there |
| The pages work in a browser | The first administrator and a colleague, walked through in Edge: 39 checks, on a desktop and on a phone | All passed, with no errors in the browser's console |
| The three-company sandbox still works | Its 45 end-to-end checks and the 27 checks of its browser walk, on a copy running the new code, after step 1 and again after step 2. Then each of its three orderers stopped in turn | All passed. With one orderer stopped nothing was refused: the message after the leading orderer stopped took 8 seconds. With two stopped nothing was written |
| Two companies share a workspace through their own apps | `npm run test:companies`: three companies, each launched from the template in a folder of its own, 51 checks | All passed. North started a workspace from South's card, South accepted the invitation, and the workspace was ready at both 8 to 15 seconds later with nobody clicking again. A message in an open channel was endorsed by both companies' peers |
| An invitation that was changed on the way is refused | One with a company's address altered, and one describing the invited company under another certificate | Both refused, and the company joined nothing |
| A company outside a workspace cannot tell it exists | The third company asked its own app about the first two's workspace | Not found. Its node holds no part of it |
| Three companies share a workspace | North started one with South and Third Coast. South accepted first, Third Coast later | Usable 8 to 16 seconds after the second company joined. The third read what was said before it arrived, approved the rules for itself, and all three talked |
| Nothing is refused while an invited company has not answered | The two companies that had joined wrote one message after another, each sent once: 12 in the check, then 24 and 48 in two longer runs | All taken. About one in three went first to the absent company's orderer, which turned it away. The app offered it again and it was written a second or so later. Before that was fixed, a third were refused |
| A shared workspace survives an outage only while more than half remain | South's peer and orderer stopped | The workspace of two refused messages. North's own workspace and the workspace of three carried on. When South returned, the workspace of two took messages again and South had what it missed |
| A workspace of three does not notice one company stopping | The orderer that led the workspace was stopped, and another company wrote at once | All 6 messages taken. The first took 8 seconds, while the two orderers left chose a new leader |
| It says so plainly when too few are left | A second orderer stopped, leaving one of three | One message had already been taken by the last orderer and was never confirmed. The app said that after 30 seconds, and that it might still be written. The next was refused at once. When the orderers returned, a message went through 12 seconds later without being sent again |
| Sharing a workspace by clicking | Two administrators in Edge: copy a card, start a workspace, accept the invitation, talk. 29 checks | All passed. The new workspace appeared for both without reloading the page |
| A release can be published and downloaded | `npm run images -- --push` sent the three images to a registry. Each server held only Docker, the template's two files and a `company.json` | `./chat up` downloaded the images and launched the company in 34 to 39 seconds |
| The published images are the tested ones | GitHub's own machine, a clean Ubuntu server, built release 0.3.0's images, ran the one-company check on them, and started a company with `./chat up` from the template as it comes. Only then did it publish them | 86 checks passed there and the launch took 25 seconds. The three images are public: anyone downloads them with no account |
| A new company's first start | A second clean GitHub machine, signed in to nothing that holds the images and with no rights on the repository, took the public template as it comes and ran `./chat up` | From nothing to a running company in 45 seconds, download included |
| The chat gets its own HTTPS certificate | Each server asked a certificate authority for one. The authority was Pebble, the test server Let's Encrypt publishes, and it checked each name by calling the server on port 80 or 443 | Issued for both companies. Plain HTTP was sent on to HTTPS, and the sign-in cookie was marked for HTTPS only |
| Only what should be open is open | A machine that belongs to neither company tried the ports of each server | Open: 443, 80, 7051, 7050 and 7055. Closed: the app itself, the certificate authority, the database, and the orderer's admin and status ports |
| A server says truthfully whether it reaches another | Aster's node tried Dune's from a pasted card: as it was, with Dune's orderer stopped, and from a forged card giving Dune's addresses under another root certificate | All three addresses reached and proven. With the orderer stopped, its two addresses were named as silent. With the forged card: something answers, but it is not that company's node |
| Two companies on two servers share a workspace | `npm run test:servers`: 59 checks. Aster started a workspace from Dune's card and Dune accepted | Ready at both 8 to 12 seconds later, across the network. Every message was endorsed by both peers, each on its own server, and both servers ended with the same ledger |
| A server that restarts comes back by itself | Dune's whole server was switched off, then on | Meanwhile the workspace of two refused messages and Aster's own carried on. Dune's chat answered within 2 seconds of its Docker being up, with people still signed in |
| A lost server is replaced from a backup | `./chat backup` on Aster's server. Then the server was destroyed with everything on it, and `./chat restore` run on an empty one at the same names | The backup paused the chat for 28 to 30 seconds. The restore took 22 to 28 seconds. Passwords, the sign-in from before the backup and the HTTPS certificate still worked. What was said in the shared workspace after the backup came back from Dune's server. What was said at home after it was gone |
| A restore is honest about what a company kept to itself | Inside the shared workspace Aster's people had a channel of their own. After the backup one message was written there and one was edited. Then the server was lost and restored | The channel came back as it was at the backup and took new messages. The message that had been edited showed its old words, could no longer be changed, and the app said why. The shared workspace was whole again within seconds |
| A bad restore does no harm | The wrong passphrase, a copy with one byte changed, a copy cut short, and a `company.json` for another company | Each was refused, and the server was left empty |
| Running companies move to a new release | `npm run test:upgrade`: two companies sharing a workspace, started with release 0.2.0's files and images, then given 0.3.0's one after the other. 20 checks | Each moved in 19 to 22 seconds. People stayed signed in and nothing was lost. In between, the two kept talking with one on each release, because the chat's rules were the same in both. The new files with the old release, and the old files with the new one, were each refused in plain words |
| A person is removed for good | `npm run test:company`, now 105 checks. A person was added, wrote a message, and was removed. A copy of her key, taken beforehand, was then tried straight against the ledger, past the app | Removed in 2.1 seconds. Her session, her password and her link stopped working, and her key was gone from the server. The ledger itself refused the copy of her key. What she wrote stayed, and her handle could not be given out again |
| A removed person is refused by every company | North removed a person who was on two shared workspaces. A copy of his key was tried through South's node and through Third Coast's | Both refused it, 5 seconds after North's administrator clicked. Both companies' people saw that he had left, and could no longer add him to a conversation |
| A person is removed while another company is away | South's node was stopped. North then removed a person who was on two workspaces shared with South | She was locked out at once, her certificate revoked and her key destroyed. North's page listed the two workspaces as still to be told. When South's node returned, North's server finished by itself 10 seconds later, and South's node refused a copy of her key |
| A company joins a workspace that already exists | North proposed adding Third Coast to its workspace with South. South agreed. Third Coast accepted the invitation | Added once both had agreed. Third Coast's node caught up in 10 seconds, and its people read everything said in the open channels before it came, but not what North's people had said among themselves. An invitation whose cards did not match the workspace's rules was refused |
| A proposal can be withdrawn | South proposed removing Third Coast. North tried to withdraw it, South withdrew it, and North then tried to agree to it | Only South could withdraw it. Afterwards nobody could agree to it, every company saw it as withdrawn, and nothing had changed |
| A company leaves, and one is removed | Third Coast proposed leaving a workspace of three, and North agreed. On another workspace South proposed removing Third Coast, and North agreed | Each took effect with two of three, the second without Third Coast's consent. The workspace disappeared for Third Coast's people 30 to 34 seconds later and stayed gone. The two that remained carried on |
| A company is taken back | South and North took Third Coast back on the workspace it had been removed from. In the meantime Third Coast had removed one of its own people | Before Third Coast had even accepted, South's node refused a copy of that person's key: the list of revoked certificates had come with Third Coast's card. Third Coast accepted, its node read on from where it had stopped in 4 seconds, and its people read what had been said while it was away |
| A workspace made after a removal refuses the removed | South started a new workspace from North's card, after North had removed two people | Its first block already held North's list. A copy of the key of someone North had removed long before could not even join the new workspace's directory |
| A card that does not add up costs nothing | A card whose orderer certificate was not signed under its root certificate, and one carrying another company's list of revoked certificates. Each was pasted, used to start a workspace, or put in a proposal | Refused each time, with the reason. The node still held every card it had held before. `npm run test:companies` is now 115 checks |
| Ten minutes off, then back | A company left a workspace of three and stayed off for ten minutes while the other two went on writing. Then they added it again | It stayed off the whole time. Its peer asked the others for new blocks once a minute and was turned away each time. Added again, it was ready 2 seconds after accepting, and its people read the ten minutes they had missed |
| The new pages work in a browser | Three administrators in Edge: remove a person, add a company, agree, hand over the invitation, leave, take the company back, remove it. 55 checks, on a desktop and on a phone | All passed. Removing a person took 3.4 seconds. The ledger panel said each step in words, and no browser's console showed an error |
| A workspace moves to newer rules only when everyone is ready | `npm run test:upgrade`: two companies sharing a workspace on release 0.3.0, moved to 0.4.0 one after the other. 29 checks | Each moved in 27 to 28 seconds. The first one's own workspace went to rules 2 at once. The shared one stayed on rules 1, with the two companies still talking, until the second had moved too, and went to rules 2 by itself four seconds later. A person removed in between was refused everywhere at once |
| The three-company sandbox works with the new rules | Its 45 end-to-end checks and the 27 checks of its browser walk, on a copy running the step 4 code | All passed |
| Step 3 still holds on the new release | `npm run test:servers` with release 0.4.0: two companies on two stand-in servers, 59 checks | All passed: launch from a registry, HTTPS, a shared workspace, a restart, a backup and a restore |

**The stand-in for the internet.** Step 3 needs two servers, and one computer was at hand. So each company's server was a container running a Docker of its own, at an address of its own, holding nothing but Docker. Around them ran a name server that knew each company's three names, a registry holding the released images, a certificate authority, and a machine belonging to nobody, to see which ports were open. The two servers shared nothing but that network: each reached the other only by name, and only through a port the other had opened. `scripts/rig.mjs` builds it.

**A Docker that slipped.** The step 4 lines were run on 14 November on a computer that had just slept for seven hours. Its Docker Desktop then failed a request now and then with an empty error, and sometimes hung when asked to stop a container. The checks therefore give such a command again, and say at the end of each run how often they had to: between no times and three times a run. Nothing in a company's own containers was affected.

Not run yet:

- Two real servers on different networks. Everything above ran on one computer, except the two lines that ran on GitHub's machines: one company at a time, never two connected. Step 3's servers were separate Dockers with separate addresses, which is as near as one computer gets.
- Let's Encrypt itself. The certificates came from its test server, by the same protocol. The real one needs a public name.
- A restore in a workspace of three while the other two carry on writing.
- Step 4 between two servers. It ran between companies on one machine, each with its own keys and its own Docker project.
- A workspace of two losing one of its companies.
- A company taken back after days. The longest it was off in testing is ten minutes.

## What each company runs

| Part | What it is for | Who must be able to reach it |
| --- | --- | --- |
| Chat app | Where the company's people sign in and chat | Only the proxy, once HTTPS is on. Without it, a port of the machine you choose, over plain HTTP |
| Proxy | Answers for the chat over HTTPS, and gets and renews the certificate for its name | The company's people, on ports 443 and 80 |
| Certificate authority | Signs a certificate for each person and each node | Nobody outside the server |
| Peer | Holds the company's copy of each workspace and checks every block | Partner companies' nodes, on port 7051 |
| Orderer | Takes part in putting messages in order | Partner companies' peers, on port 7050, and their orderers, on port 7055 |
| Agent | Joins the company's nodes to a workspace when an administrator shares one. It holds the node administrator's key, so that the chat app does not have to | Nobody. It reaches out to partner companies' peers, to ask them to endorse the rules |
| The chat's rules | The same program at every company | Nobody outside the server |

- **Size.** One company's whole server, app included, used 300 MB of memory when idle. A server with 2 CPUs, 4 GB of memory and 40 GB of disk is plenty to start.
- **Names.** Each company needs three names it controls, for example `chat.aster.example`, `peer.aster.example` and `orderer.aster.example`. The two node names are written into certificates and into every shared workspace, so choose them once. `./chat up` refuses to start if they have changed.
- **Certificates.** The company's root key is made on its own server at the first start, and lasts fifteen years. Its certificate authority signs the nodes and the people under it, for ten years each. Partners trust them because that root certificate is in the company's card. Only the chat needs an ordinary web certificate, and the server gets that one by itself.

## Launch your own

1. Get a machine with Docker.
2. Copy the template folder and fill in `company.json`: the company's name, its ID, its three names and its first administrator.
3. Run `./chat up`.
4. Open the link it prints, and choose a password.

```bash
./chat up
```

The template is the [node-template](../node-template) folder of this repository: `company.json`, the `chat` command and `compose.yaml`. Its [README](../node-template/README.md) is the runbook: every setting, every command, and what is kept in which volume. The same files are published by themselves as the template repository [fabric-chat-node](https://github.com/quirq-ai/fabric-chat-node), where **Use this template** makes a company's own copy.

`./chat up` works in order and checks each step before the next: it makes the root key, starts the certificate authority, has it issue the nodes their certificates, creates the home workspace, deploys the rules, and starts the app. The first run took 24 to 26 seconds. A later run takes about 12 seconds and changes nothing that is already in place. If a step fails, it says which one and why, and starts nothing after it.

As the template comes, the chat answers over plain HTTP on the machine itself and the node is closed to every other server. That is right for a first look. The next section opens it up.

`./chat up` downloads the three images from GitHub's container registry, where they are public, so a server needs nothing but Docker. To run your own build instead, run `npm run images` in this repository and put `fabric-chat` in `images`.

## Add people

![An administrator adds a person and gets a one-time link to pass on](screens/company-people.png)

- **An administrator adds a person in the app.** The company's certificate authority signs a certificate for them, and they join the workspace's directory.
- **The person chooses their own password.** The administrator gets a one-time link to pass on. It works once, for seven days. No administrator ever sees a password, and the server keeps only a hash of it.
- **A person's ID reads like an email address:** `alice@aster.example`. The part after the @ is the company's ID, a domain name the company owns, so no two companies can end up with the same one.
- **The first administrator is named in `company.json`.** `./chat up` prints their link. An administrator can make others, and whoever runs the server can let a locked-out administrator back in with `./chat admin-link`.
- **The person's key stays on the company's server**, locked with a key kept in a separate volume. As with company email, this means whoever runs the server could act as any of its people. Keeping keys on people's own devices is a later step.

An administrator can remove a person too: see "Living with it". Still to build: signing in through a company's existing single sign-on.

## Put it on the internet

A server is reachable when three things are true: its names point at it, the right ports are open, and it has a certificate.

1. **Point three names at the server**, with your DNS provider: the chat's, the peer's and the orderer's.
2. **Add two lines to `company.json`** and run `./chat up` again.

```json
  "https": "auto",
  "node": { "address": "0.0.0.0" },
```

| Port | Who reaches it | What answers |
| --- | --- | --- |
| 443 and 80 | The company's people | The chat, over HTTPS. Port 80 only sends browsers on to 443 and lets the certificate authority check the name |
| 7051 | Other companies' servers | The peer |
| 7050 and 7055 | Other companies' servers | The orderer: 7050 for their peers, 7055 for their orderers |

- **The certificate comes by itself.** With `"auto"` the server asks Let's Encrypt for a certificate for the chat's name, proves it answers to that name, and renews it. A company with its own certificate authority names that one in its place.
- **Nothing else is opened.** `./chat up` writes everything the server opens into one file, `compose.generated.yaml`. The certificate authority, the database and the admin ports are never in it.
- **The node's own traffic is encrypted and signed** with certificates from each company's own authority. Anyone can connect to the peer's and the orderer's ports, as with any Fabric network, but a node acts only on a request signed by a member of the workspace concerned.
- **Docker opens ports past a firewall on the same server.** To limit who can reach them, use the firewall your hosting provider puts in front of the server.

The [runbook](../node-template/README.md) has each step in full.

## Talk to another company

![Swap cards, invite, accept, agree on the rules](many-connect.svg)

An administrator opens **Other companies** in the app.

![An administrator pastes another company's card and sees who it is from](screens/companies-start.png)

1. **Swap cards.** Each administrator copies their company's card and sends it to the other, by email or any other way. A card holds the company's name, its ID, its root certificate and where its nodes are. Once the company has removed someone, it holds its list of revoked certificates too. Nothing in it is secret.
2. **One of them starts the workspace.** They give it a name and paste the other's card. Their node builds the new ledger's first block from the two cards, joins it, and hands back an invitation: that block, with both cards.
3. **The other accepts.** Their node first works out for itself what the block should say for those cards, and joins only if the block says exactly that.
4. **The nodes agree on the rules by themselves.** Each company approves the chat's rules for itself, and one of them commits once more than half have. Nobody clicks again. In the tests the workspace was ready 8 to 15 seconds after the accept.

![Before joining, the other administrator sees who is on the workspace, with each company's fingerprint](screens/companies-accept.png)

The shared workspace then appears at the left edge of the chat for everyone at both companies, without reloading the page. People open channels and direct messages in it as they do at home.

![People of two companies in one workspace, each through their own company's node](screens/companies-chat.png)

- **The app says whether your server reaches theirs.** When an administrator pastes a card, and again when they check an invitation, their node tries the other company's peer and orderer. It says if one does not answer. It also says if what answers is not that company's node: the certificate it shows must be signed under the root certificate on the card. Over the internet a closed port is the likeliest thing to be wrong, and without this a workspace would simply never become ready.
- **A fingerprint guards the cards.** A card shows a fingerprint of the company's root certificate. The two administrators read it to each other once, by phone or in person. Without that, someone in between could swap a card for their own.
- **A changed invitation is refused.** Whoever starts a workspace cannot slip in a company, an address or a rule: the other side rebuilds the rules from the cards and compares. In the tests an invitation with one address altered was turned down.
- **Both companies must be online.** In a workspace of two, a message needs both companies' peers to endorse it and both orderers to order it. In a workspace of three or more, it needs more than half: when one company's node stops, the others carry on, and the first message afterwards can take up to ten seconds while their orderers choose a new leader. A partner's outage pauses a workspace of two and nothing else: your home workspace carries on.
- **Nobody can write as another company's people.** Every message is signed with its author's key, and it counts only when another company's peer has checked it too.
- **Each company keeps a full copy** of every open channel and of every conversation its own people are in. Deleting a message blanks it, but cannot take it out of the copy the other company already holds. A conversation among your own people only stays on your node, and the others receive hashes.
- **Three or more companies.** Paste several cards when starting the workspace, and send every company the same invitation. It is usable once more than half have accepted, and a company that accepts later catches up on what was said.

The companies on a workspace can change later: see "Living with it". What is not built:

- **A private store for two companies out of three.** In a workspace of three or more, a conversation among people of two of the companies is kept by all of them, and the app says so before it is created. The sandbox can keep such a conversation between the two, in a store named by joining their IDs with a dash. A domain name may contain a dash, so that name needs a new rule first.

Four traps were found on the way. All four are fixed.

- **Orderers that start at different times.** Two companies' orderers could not reach agreement: the first link between them was made before the second company had joined, without a certificate, and Fabric kept using that link. Each orderer now has a second port, used only between orderers and strict about certificates.
- **A company that joins late.** It can read and write at once, because Fabric quietly passes its requests to the other companies' peers. But until it approves the rules for itself, its own peer endorses nothing, and the workspace cannot survive another company's outage. Each company's node now approves for itself as soon as it joins, and calls the workspace ready only when its own peer can run the rules.
- **An invited company that has not answered.** Its orderer is named in the workspace's rules from the start, so the other companies' peers hand it a share of the messages. It does not know the workspace yet and turns them away, and Fabric's peer then gives up instead of trying another orderer. In a workspace of three, a third of the messages were refused that way. The app now offers a message the orderers did not take to them again, for up to half a minute. That is safe: a message keeps one ID, and a ledger writes an ID once. The same wait covers the seconds a workspace's orderers need to choose a new leader after a company's node stops. The earlier test runs had passed by luck, at two chances in three each time.
- **A minute's wait for something nobody has.** After a restore, a peer meets messages it should hold and does not: the ones its company's people wrote among themselves after the backup. Fabric waits a minute at each for another peer to supply it. No other peer can, because nobody else was ever sent them. With two such messages a shared workspace took 109 seconds to catch up. The template now sets that wait to three seconds, and with six such messages it took 9.

## Back it up

```bash
./chat backup
```

- **One file holds everything**: the ledger, every key, the accounts and the settings. The chat pauses for about half a minute while it is made.
- **The file is locked with a passphrase you choose.** It holds the company's root key, so nobody can open it without the passphrase, you included. Keep the two apart, and keep the file off the server.
- **`./chat restore` brings the company back on an empty server**, with the same `company.json`. It refuses a wrong passphrase, a file that was changed or cut short, and a server that already holds something.
- **A shared workspace heals itself.** What was said in it after the backup comes back from the other companies' servers.
- **What a company kept to itself does not.** That is its own workspace, and any conversation among its own people only, even inside a shared workspace. What was said there after the backup was held by no other server and is gone. A message there that was edited after the backup shows its old words and can no longer be changed: the app says so. Back up as often as you can bear to lose.
- **Restore once, onto one server.** Two servers running as the same company would each sign in its name.

## Living with it

Step 4 is what a company needs after the first day: people leave, the software moves on, and the companies on a workspace change. The [runbook](../node-template/README.md) says which buttons to press. This is what happens underneath.

**A person leaves.** An administrator removes them in the app.

![Before removing a person, the administrator is told what it means](screens/company-remove.png)

- **Locked out at once.** The account is closed: no session, no password, no link.
- **Revoked and destroyed.** The company's certificate authority revokes their certificate, and the server deletes their key.
- **Every workspace told.** A certificate authority that revokes a certificate changes nothing on a ledger by itself: every node goes by what the workspace's own rules say. So the company's node writes its list of revoked certificates into the rules of each workspace it is on. A company may change that part by itself, because it is its own entry. From the block that holds it, every company's node refuses the certificate.
- **A workspace joined later is told from the start.** The list travels with the company's card. The rules of a workspace the company is put on then name its revoked certificates from the first block, before the company's own node has done anything. A list counts only if the company's own authority signed it.
- **The record stays.** What they wrote keeps their name. The directory says when they left, and their handle is never given to anybody else.

**The rules move on.** The chat's rules are numbered, and a workspace runs one number at a time.

- **A release runs the newest rules it knows and the ones before.** Release 0.4.0 runs rules 2 and rules 1, each in a container of its own.
- **A company's own workspace moves when its server does.**
- **A shared workspace moves when every company on it is ready.** Each node says so for itself, as soon as it runs a release that knows the newer rules. The node that makes it everyone puts them in force.
- **Until then nothing breaks.** Companies on the old release and on the new one compute the same results under the old rules, so they keep talking.

**One company more, or one fewer.** Who is on a workspace is written in its rules, and Fabric changes those when more than half of the companies' administrators have signed.

![Another company's administrator finds the proposal and can agree to it. The ledger panel beside it says in words what has happened so far](screens/companies-proposal.png)

- **A proposal lives on the workspace's own ledger.** One company's node writes the change down and signs it. The others see it in their own apps, with nothing sent by hand.
- **Each node checks before it signs.** It works out for itself what the change should be for that company's card, and signs only if the proposal carries exactly that.
- **The new company gets an invitation**, as in "Talk to another company", except that it carries the workspace's rules as they stand now. Its node joins only if those rules name exactly the companies on the invitation's cards.
- **It then holds the whole history** of the open channels. That cannot be undone, which is why the others must agree first.
- **Leaving is the same change in reverse**, and so is removing a company that has gone silent. It needs more than half of the companies, not the consent of the one concerned.
- **A company that left can be taken back.** It is proposed and agreed like any other, and accepts a new invitation. Its node kept the copy it had, so it reads on from where it stopped.
- **The ledger panel says each of these in words**: who proposed what, who agreed, which companies' administrators signed the change, and which company wrote its list of revoked certificates into the rules.

Eight traps were found on the way. All eight are handled.

- **A node that is voted off is not told.** That is how Raft works: the others stop talking to it, and its own orderer goes on holding the old rules, for up to ten minutes by Fabric's defaults. So a node asks the other companies' orderers who is on the workspace, not only its own. Once they have turned it away three times running, it knows it has left.
- **A node that has left still answers from its old copy.** Its peer holds the workspace as it was, and asked about it, replies as if nothing had happened. The first build asked, and the workspace came back for that company's people four seconds after it had left. Only the walk through the pages showed it. A node now never asks its own peer about a workspace it has left, and a company that is taken back counts as ready only when its peer has read past the rules it was invited under.
- **A peer that is turned away asks again less and less often**, up to an hour apart by Fabric's default. A company taken back after a few days would have waited up to an hour for its node to notice. The template stops the pauses growing at one minute.
- **An orderer takes a change before the orderers have agreed on it.** With too few of them running they never do, yet the one that took it had already said yes. The first build then reported a workspace as told about a revoked certificate when it was not. A node now counts a workspace as told only once it has read the list back from that workspace's rules.
- **A note written just after a change can be turned down.** When a company's agreement is the one that carries a change, the app writes that agreement on the ledger a moment later. For that moment the peers still choose endorsers from the old list of companies, and a note that a company just taken off helped to endorse is rejected by every peer. The change itself is in force. The app now tries the note again a few times, and the list of proposals closes a finished one whenever anyone looks.
- **A script that checks a card must not carry on when the check fails.** The node's agent is a shell script, and in one place the shell did not stop at a card that failed its check. It went on with no company ID, and cleared the folder of every card the node knew. A test with a forged card found it. Release 0.3.0 has the same fault, and its page lets such a card through. Tried on two companies running 0.3.0: starting a workspace with a card that does not add up was refused with an error that explained nothing, and the node was left knowing only a half-made entry for that card. The workspaces it already shared went on working, and the next `./chat up` put its own card back. From 0.4.0 the node checks a card as it is pasted, refuses one that does not add up with the reason, and keeps every card it held.
- **Rules that run as a service can be swapped without anyone agreeing.** Fabric knows where a company's rules container is, not what is in it. What keeps companies honest is that their results must match. So rules 1 are kept exactly as release 0.3.0 ran them, in a folder that is never edited, and a workspace changes rules only through Fabric's own approvals.
- **Only the certificate authority's own administrator may list what is revoked.** The app's own identity may revoke a person's certificate but not ask for the list. The node's agent fetches it.

## What had to change in the code

| | In the sandbox | On a company's own server | Status |
| --- | --- | --- | --- |
| Keys | One run makes every company's keys on one machine | Each company makes its own on its own server. Only its card leaves it | Done |
| Node certificates | `cryptogen`, Fabric's test tool | Issued by the company's own certificate authority | Done. The root key is on the server, not yet kept offline (step 5) |
| Settings | `network.json` lists every company and every workspace | `company.json` describes one company | Done |
| Workspaces | Fixed when the network starts | A home workspace at launch. Shared ones by invite and accept | Done. A company is added or removed later when more than half of the companies agree |
| Links between orderers | The same port as everything else | A second port that insists on certificates | Done |
| App server | Plays all three companies, with no sign-in, and holds everyone's keys in plain files | One company. Real sign-in. Keys locked on disk. An administrator role | Done, with passwords. Single sign-on is later |
| "Who holds this message" | Asks every company's peer | Asks your own peer. For the other companies it says what Fabric's rules make true, and that their peers were not asked | Done |
| The chat's rules | Built on the spot by `net:up` | A released image. The same version at every company in a workspace | Done. Release 0.3.0 is public on GitHub's container registry, and `./chat up` downloads it |
| How people reach the chat | A port of the laptop, over plain HTTP | HTTPS, through a proxy that gets and renews its own certificate | Done. Tested with Let's Encrypt's test server, not with Let's Encrypt itself |
| How nodes reach each other | One Docker network on one machine | By name, through three ports the company opens | Done, on a stand-in for two servers |
| Backups | None. `net:down` removes everything | One locked file, and a restore on an empty server | Done. Mending a message that was edited after the backup is not built |
| Moving to a new release | Start again | Replace two files, change one line, run `./chat up` | Done, from 0.3.0 to 0.4.0, a release that brings new rules. A shared workspace moves to them once every company on it runs the new release |
| People who leave | Stay for ever | An administrator removes them: the account is closed, the certificate revoked, the key destroyed, and every workspace told | Done |
| The chat's rules over time | One set | Numbered. A release runs the newest set and the one before it | Done, for rules 1 and 2 |
| Company IDs | `AsterMSP`, letters and digits only | A domain name the company owns | Done |
| A private store for two of three companies | Named by joining the two IDs with a dash | Needs a naming rule that works for domain names | Not built |

The chat's rules changed twice. For step 1 they learned to accept a domain name as a company's ID. For step 4 they became rules 2: they say their own number, a company can say that one of its people has left, and the companies on a workspace can propose and agree to add or remove a company. The sandbox runs the newest rules.

## The GitHub repositories

Two, in the end. Add a third only if you need it.

![The product repository publishes images; each company runs them from its own copy of the template](many-repos.svg)

| Repository | What is in it | Who uses it | Today |
| --- | --- | --- | --- |
| `fabric-chat` | The chat's rules, the app, the admin tool, the sandbox and the documents | You, and anyone who wants to read or change the code | Exists, public, under `quirq-ai`. Its **Publish the images** workflow builds the three images, starts a company with them as a check, and publishes them to GitHub's container registry |
| `fabric-chat-node` | A template: `compose.yaml`, `company.json`, the `chat` command and the runbook | Every company. Each makes its own private copy from it | Exists, public, under `quirq-ai`, as a template repository: **Use this template** makes a company's own copy. It is a copy of the `node-template` folder of `fabric-chat`, which stays the source because the tests launch from it: copy the folder across at each release. A company launches from its copy as it comes, because the images are public |
| `fabric-chat-directory`, later and only if needed | A public list of company cards | Companies looking for one another | Not needed yet |

Where the folders are today:

| In the plan | Today |
| --- | --- |
| `fabric-chat/chaincode` | `chaincode/chat` |
| `fabric-chat/app` | `server`, `web` and the `Dockerfile` at the top |
| `fabric-chat/ctl` | `ctl`: the admin tool a company's server runs at each start |
| `fabric-chat/sandbox` | `network` and `network.json`: the three-company sandbox |
| `fabric-chat-node` | `node-template`, copied to the `fabric-chat-node` repository at each release |
| The `connect` commands of `ctl` | `ctl/workspaces.sh` and `ctl/agent.sh`. `docs/lab` keeps the first experiment |

- **How a release reaches a server.** A version tag on `fabric-chat`, or a click in its Actions tab, makes GitHub check the code, build the three images, and start a company with them: once step by step with the one-company check, and once with `./chat up` from the template as it comes. Only then does it publish them to GitHub's container registry. A company replaces its `chat` and `compose.yaml` with that version's, changes `release` in its `company.json`, and runs `./chat up` again. Its server only ever downloads images. The template is still copied to `fabric-chat-node` by hand.
- **Why not one repository.** A company should not have to read or build source code to run its node. Its copy of the template holds only its settings, so it stays small and rarely changes.
- **Why not more.** The rules, the app and the tool still change together, and one repository lets one change cover all three. Split the rules into their own repository on the day another company wants to review rule changes on its own.
- **What never goes into any repository.** Private keys, passwords, and the `.env` file `./chat up` writes. On a company's server none of the first two is ever written into the folder at all: they stay in Docker volumes.

## Build order

| Step | What gets built | Done when | Status |
| --- | --- | --- | --- |
| 1. One company, properly | `company.json`, `chat up`, the app for one company with real sign-in, the home workspace | A new company on a clean machine is chatting among its own people within ten minutes | Built. From an empty folder to the first administrator's link took 24 to 26 seconds, on the machine the images were built on. Not yet tried on a second machine |
| 2. Connect two | Cards, invite and accept as buttons in the app. Three companies that were each set up separately share workspaces | The lab's result, reached by clicking rather than by script | Built, on one machine. `npm run test:companies` launches three separate companies and connects them. The teaching sandbox is still the older three-in-one network |
| 3. Two real servers | Published images, the node's ports opened, real names, HTTPS, firewall rules, backups | Two companies on different networks exchange messages over the internet | Built, and proven on a stand-in: two Dockers with their own addresses on one computer, 59 checks in `npm run test:servers`. The images are public on GitHub's registry. The last step is yours to give: two real servers, and three names for each |
| 4. Living with it | Removing a person, moving every company to a new version of the rules, adding a company to an existing workspace | Each has been done once, start to finish, in the sandbox | Built. Each was done start to finish between companies launched from the template on one machine: `npm run test:company`, `test:companies` and `test:upgrade`. Leaving a workspace was added. Mending a message that was edited after a backup was left out |
| 5. Hardening | Keys in a hardware module or on people's devices, the certificate authority's key offline, monitoring | Someone outside the team has reviewed it | |

## Decisions

Ten of these are decided. Two are still open in part: the name, and who may reach a node's ports.

1. **Company IDs: a domain name the company owns.** Decided, and built.
2. **How people sign in: passwords for now.** Each person chooses their own from a one-time link. The company's existing single sign-on can come later.
3. **Where it runs: Docker Compose on one server per company.** Decided, and built. Kubernetes can wait.
4. **A name, a licence, and whether the code is public.** The code is public: both repositories have been since November 2026. Public code lets another company see exactly what it is being asked to run. The licence is MIT: anyone may use, change and pass on the code, as long as the copyright notice stays with it. The name is still open.
5. **Who is on a shared workspace: the companies named when it is started, and after that whoever more than half of them agree to add or remove.** Decided, and built. It is what Fabric's own rules for a channel say. A company can be removed without its consent, and that is deliberate: a workspace must be able to part with a company that has gone silent.
6. **HTTPS: a proxy on the same server that gets its certificate from Let's Encrypt.** Decided, and built. One line in `company.json` and no certificate to buy or renew by hand.
7. **Backups: one file, locked with a passphrase, made by hand or on a schedule.** Decided, and built. Sending it off the server is left to the company.
8. **Where the images are published: GitHub's container registry under `quirq-ai`, public.** Decided, and done for release 0.3.0. Any company downloads them without an account. They are built for Intel and AMD processors only.
9. **Who may reach a node's ports: anyone, or only known partners.** Still open. Today they are open to anyone and guarded by certificates and signatures, as Fabric intends. A company that wants more limits them at its provider's firewall, to the addresses of the companies it shares a workspace with.
10. **A shared workspace moves to newer rules when every company on it is ready.** Decided, and built. Fabric would let more than half force the move. Waiting for everyone means no company is shut out of a workspace by another company's timetable. The price is that one company that never moves holds the others on the old rules.
11. **Removing a person cannot be undone, and a handle is one person's for good.** Decided, and built. What a person wrote keeps their name, so that name must never come to mean somebody else.
12. **A company speaks for its own people.** Decided, and built. The chat's rules let anyone at a company say that a colleague has left. The app lets only an administrator. That matches where the trust already is: whoever runs a company's server can sign as any of its people.
