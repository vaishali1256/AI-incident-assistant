"use strict";

// Log lines can contain anything, including HTML from an attacker. This page
// therefore only ever sets textContent, and never builds HTML from data.

const $ = (id) => document.getElementById(id);
const ACTIONS = {
  restart_deployment: (a) => `Restart the deployment “${a.deployment}”`,
  rollback_deployment: (a) => `Roll the deployment “${a.deployment}” back to its previous version`,
  scale_deployment: (a) => `Run ${a.replicas} replicas of “${a.deployment}”`,
};
const RESULTS = {
  running: "The runner is carrying it out now.",
  done: "Done.",
  failed: "It did not work.",
};

let client;
let scope;
let selected = null;
let canApprove = false;
let shown = "";

function element(tag, text, className) {
  const made = document.createElement(tag);
  if (text !== undefined) made.textContent = text;
  if (className) made.className = className;
  return made;
}

function notice(text) {
  $("notice").textContent = text;
}

async function call(path, options = {}) {
  let token;
  try {
    token = (await client.acquireTokenSilent({ scopes: [scope], account: client.getActiveAccount() })).accessToken;
  } catch (error) {
    if (!(error instanceof msal.InteractionRequiredAuthError)) throw error;
    await client.acquireTokenRedirect({ scopes: [scope] });
    return new Promise(() => {}); // The browser is leaving the page.
  }
  const response = await fetch(path, {
    ...options,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
  });
  const body = await response.json();
  if (!response.ok) throw new Error(typeof body.detail === "string" ? body.detail : `The server answered ${response.status}.`);
  return body;
}

function showList(incidents) {
  const buttons = incidents.map((incident) => {
    const button = element("button");
    button.type = "button";
    button.setAttribute("aria-current", String(incident.id === selected));
    button.append(
      element("strong", incident.title),
      element("span", incident.status, incident.status),
      element("span", `${when(incident.firedAt)} · ${incident.cause ?? "not diagnosed yet"}`, "quiet"),
    );
    button.addEventListener("click", () => {
      selected = incident.id;
      refresh();
    });
    return button;
  });
  $("list").replaceChildren(...(buttons.length ? buttons : [element("p", "No incidents yet.", "quiet")]));
}

function when(time) {
  return time ? new Date(time).toLocaleString() : "unknown time";
}

function showDetail(incident) {
  // Rebuilding the same content would lose keyboard focus every few seconds.
  const now = JSON.stringify([incident, canApprove]);
  if (now === shown) return;
  shown = now;

  const parts = [
    element("h2", incident.title),
    element("p", `Started ${when(incident.firedAt)}. Status: ${incident.status}.`, "quiet"),
  ];
  const found = incident.diagnosis;
  if (!found) {
    parts.push(element("p", "The assistant is still working on a diagnosis."));
  } else {
    parts.push(
      element("p", found.summary),
      element("p", `Cause: ${found.cause}. Confidence: ${found.confidence}.`, "quiet"),
    );
    if (found.evidence.length) {
      const list = element("ul", undefined, "evidence");
      list.append(...found.evidence.map((line) => element("li", `${line.time ?? ""} ${line.text}`.trim())));
      parts.push(element("h3", "Evidence"), list);
    }
    if (found.passage) {
      parts.push(element("h3", `Runbook: ${found.passage.title}`), element("blockquote", found.passage.content));
    }
    parts.push(element("h3", "Next step"), element("p", found.advice), ...showAction(incident, found.action));
  }
  $("detail").replaceChildren(...parts);
}

function showAction(incident, action) {
  const approval = incident.approval;
  // After a decision, show what was decided on, even if the proposal changed.
  const describe = ACTIONS[(approval?.action ?? action).type];
  if (!describe) return [];
  const parts = [element("h3", "Proposed action"), element("p", describe(approval?.action ?? action))];
  if (approval) {
    const verb = approval.decision === "approve" ? "Approved" : "Rejected";
    parts.push(element("p", `${verb} by ${approval.by}, ${when(approval.at)}.`, "quiet"));
    if (approval.decision === "approve") {
      const result = approval.result;
      const text = result ? `${RESULTS[result.status] ?? result.status} ${result.message ?? ""}` : "Waiting for the runner.";
      parts.push(element("p", text.trim(), result?.status));
    }
    return parts;
  }
  if (!canApprove) return [...parts, element("p", "Only an approver can decide.", "quiet")];

  const row = element("div", undefined, "buttons");
  const buttons = [["Approve and run", "approve", ""], ["Reject", "reject", "plain"]].map(([label, decision, look]) => {
    const button = element("button", label, look);
    button.type = "button";
    button.addEventListener("click", async () => {
      buttons.forEach((each) => { each.disabled = true; });
      try {
        await call(`/api/incidents/${encodeURIComponent(incident.id)}/decision`, {
          method: "POST",
          body: JSON.stringify({ decision, action }),
        });
        notice("");
      } catch (error) {
        notice(error.message);
      }
      shown = "";
      await refresh();
    });
    return button;
  });
  row.append(...buttons);
  return [...parts, row];
}

async function refresh() {
  try {
    const { incidents, can_approve } = await call("/api/incidents");
    canApprove = can_approve;
    selected ??= incidents[0]?.id ?? null;
    showList(incidents);
    if (selected) showDetail(await call(`/api/incidents/${encodeURIComponent(selected)}`));
  } catch (error) {
    notice(error.message);
  }
}

async function start() {
  const config = await (await fetch("/api/config")).json();
  scope = `api://${config.client}/access`;
  client = new msal.PublicClientApplication({
    auth: {
      clientId: config.client,
      authority: `https://login.microsoftonline.com/${config.tenant}`,
      redirectUri: `${location.origin}/`,
    },
    cache: { cacheLocation: "sessionStorage" },
  });
  await client.initialize();
  const answer = await client.handleRedirectPromise();
  const account = answer?.account ?? client.getAllAccounts()[0];
  if (!account) {
    notice("Sign in to see the incidents.");
    $("sign").hidden = false;
    $("sign").addEventListener("click", () => client.loginRedirect({ scopes: [scope] }));
    return;
  }
  client.setActiveAccount(account);
  $("who").textContent = account.username;
  await refresh();
  setInterval(refresh, 5000);
}

start().catch((error) => notice(`Could not start: ${error.message}`));
