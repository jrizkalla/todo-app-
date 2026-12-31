// A mock of CloudKit Web Services, strict about the one thing that is easy to
// get wrong: web auth tokens are single-use. Each accepted request spends its
// token and hands back the next one; a spent or unknown token gets 421, the
// way Apple's documentation describes.
//
// Record updates are checked the way CloudKit checks them: an "update" must
// carry the record's current change tag, and changes only the fields sent, a
// null clearing one. A "delete" must carry the tag too. Any other operation,
// the forced ones included, is refused with BAD_REQUEST, and every operation
// type seen is logged at /__operations.
//
// Control endpoints (for the driver): POST /__expire ends the session, and
// POST /__edit?record=<name> merges the fields in its body into a record, the
// way a device would.

import http from "node:http";

const PORT = 8788;
const API_TOKEN = "test-api-token";
const ZONE = "com.apple.coredata.cloudkit.zone";

/** token → userRecordName, for tokens not yet spent. */
const live = new Map();
let issued = 0;
const issue = (user) => {
  const token = `tok+${user}/${++issued}=`; // +, / and = to exercise encoding
  live.set(token, user);
  return token;
};

const records = new Map();
const operations = [];
let tag = 0;
const put = (record) => records.set(record.recordName, record);
put({ recordName: "space-1", recordType: "CD_Space", recordChangeTag: `t${++tag}`, fields: {
  CD_uuid: { value: "11111111-1111-1111-1111-111111111111", type: "STRING" },
  CD_name: { value: "Home", type: "STRING" }, CD_sortIndex: { value: 0, type: "INT64" },
  CD_colorHex: { value: "#336699", type: "STRING" }, CD_symbolName: { value: "house", type: "STRING" },
  CD_isHiddenByFocus: { value: 0, type: "INT64" } } });
put({ recordName: "todo-1", recordType: "CD_Todo", recordChangeTag: `t${++tag}`, fields: {
  CD_entityName: { value: "Todo", type: "STRING" },
  CD_uuid: { value: "22222222-2222-2222-2222-222222222222", type: "STRING" },
  CD_title: { value: "Buy milk", type: "STRING" }, CD_notes: { value: "", type: "STRING" },
  CD_stateRaw: { value: "open", type: "STRING" }, CD_bucketRaw: { value: "space", type: "STRING" },
  CD_space: { value: "space-1", type: "STRING" }, CD_sortIndex: { value: 0, type: "INT64" },
  CD_isProject: { value: 0, type: "INT64" }, CD_isNew: { value: 0, type: "INT64" },
  CD_assignedHasTime: { value: 0, type: "INT64" }, CD_dueHasTime: { value: 0, type: "INT64" },
  CD_createdAt: { value: 1700000000000, type: "TIMESTAMP" } } });

const send = (res, status, body, headers = {}) => {
  res.writeHead(status, { "Content-Type": "application/json", ...headers });
  res.end(JSON.stringify(body));
};

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://localhost:${PORT}`);
  let body = "";
  for await (const chunk of req) body += chunk;

  if (url.pathname === "/__expire") { live.clear(); return send(res, 200, {}); }
  if (url.pathname === "/__issue") return send(res, 200, { token: issue(url.searchParams.get("user")) });
  if (url.pathname === "/__records") return send(res, 200, [...records.values()]);
  if (url.pathname === "/__edit") {
    const record = records.get(url.searchParams.get("record"));
    put({ ...record, fields: { ...record.fields, ...JSON.parse(body) }, recordChangeTag: `t${++tag}` });
    return send(res, 200, {});
  }
  if (url.pathname === "/__operations") return send(res, 200, operations);

  const match = /^\/database\/1\/([^/]+)\/(development|production)\/private\/(.+)$/.exec(url.pathname);
  if (!match) return send(res, 404, { serverErrorCode: "NOT_FOUND" });
  if (url.searchParams.get("ckAPIToken") !== API_TOKEN) return send(res, 401, { serverErrorCode: "AUTHENTICATION_FAILED", reason: "bad API token" });
  const path = match[3];

  const token = url.searchParams.get("ckWebAuthToken");
  if (!token) {
    return send(res, 421, { serverErrorCode: "AUTHENTICATION_REQUIRED", reason: "request needs authorization", redirectURL: `http://localhost:${PORT}/fake-apple-signin` });
  }
  const user = live.get(token);
  if (!user) return send(res, 421, { serverErrorCode: "AUTHENTICATION_REQUIRED", reason: "token spent or unknown" });
  live.delete(token);
  const next = { "X-Apple-CloudKit-Web-Auth-Token": issue(user) };

  if (path === "users/current") return send(res, 200, { userRecordName: user }, next);

  const json = body ? JSON.parse(body) : {};
  if (path === "changes/zone") {
    const zone = json.zones[0];
    if (zone.zoneID.zoneName !== ZONE) return send(res, 200, { zones: [{ serverErrorCode: "ZONE_NOT_FOUND" }] }, next);
    const wanted = zone.desiredRecordTypes;
    const all = [...records.values()].filter((r) => !wanted || wanted.includes(r.recordType));
    // Two pages, to exercise moreComing.
    const start = zone.syncToken ? Number(zone.syncToken) : 0;
    const page = all.slice(start, start + 2);
    const more = start + 2 < all.length;
    return send(res, 200, { zones: [{ zoneID: zone.zoneID, syncToken: String(start + 2), moreComing: more, records: page }] }, next);
  }
  if (path === "records/modify") {
    if (json.zoneID?.zoneName !== ZONE) return send(res, 400, { serverErrorCode: "BAD_REQUEST" }, next);
    const out = [];
    for (const op of json.operations) {
      operations.push(op.operationType);
      const name = op.record?.recordName;
      if (op.operationType === "create") {
        if (records.has(name)) { out.push({ recordName: name, serverErrorCode: "CONFLICT" }); continue; }
        const saved = { ...op.record, recordChangeTag: `t${++tag}` };
        put(saved);
        out.push(saved);
      } else if (op.operationType === "update") {
        const existing = records.get(name);
        if (!existing) { out.push({ recordName: name, serverErrorCode: "NOT_FOUND" }); continue; }
        if (op.record.recordChangeTag !== existing.recordChangeTag) { out.push({ recordName: name, serverErrorCode: "CONFLICT" }); continue; }
        const fields = Object.fromEntries(Object.entries({ ...existing.fields, ...op.record.fields }).filter(([, field]) => field.value !== null));
        const saved = { ...existing, fields, recordChangeTag: `t${++tag}` };
        put(saved);
        out.push(saved);
      } else if (op.operationType === "delete") {
        const existing = records.get(name);
        if (!existing) { out.push({ recordName: name, serverErrorCode: "NOT_FOUND" }); continue; }
        if (op.record.recordChangeTag !== existing.recordChangeTag) { out.push({ recordName: name, serverErrorCode: "CONFLICT" }); continue; }
        records.delete(name);
        out.push({ recordName: name, deleted: true });
      } else {
        out.push({ recordName: name, serverErrorCode: "BAD_REQUEST", reason: `the mock does not allow ${op.operationType}` });
      }
    }
    return send(res, 200, { records: out }, next);
  }
  send(res, 404, { serverErrorCode: "NOT_FOUND" }, next);
});

server.listen(PORT, () => console.log(`mock CloudKit on ${PORT}`));
