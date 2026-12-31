import { describe, expect, it } from "vitest";
import { fromZoned } from "../src/dates";
import { handleMessage } from "../src/mcp";
import { TodoTools, toolDefinitions } from "../src/tools";
import { FakeCloudKit } from "./fake-cloudkit";

const TZ = "America/Denver";
// Wednesday 2026-11-11, 10:00 in Denver.
const NOW = fromZoned(2026, 11, 11, 10, 0, 0, TZ);

function setup(relationshipType: "STRING" | "REFERENCE" = "STRING") {
  const cloud = new FakeCloudKit(relationshipType);
  const tools = new TodoTools(cloud, { timeZone: TZ, weekStartsOnMonday: false, now: () => NOW });
  /** Call a tool through the full JSON-RPC path. */
  const call = async (name: string, args: Record<string, unknown> = {}) => {
    const reply = await handleMessage({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }, tools);
    if (reply.kind !== "json") throw new Error("no reply");
    const body = reply.body as any;
    if (!body.result) throw new Error(`protocol error: ${JSON.stringify(body.error)}`);
    return { isError: body.result.isError as boolean, output: body.result.structuredContent, text: body.result.content[0].text as string };
  };
  return { cloud, tools, call };
}

describe("protocol", () => {
  it("negotiates the client's version and advertises tools", async () => {
    const { tools } = setup();
    const reply = await handleMessage(
      { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18" } },
      tools,
    );
    expect(reply).toMatchObject({ kind: "json", body: { id: 1, result: { protocolVersion: "2025-06-18", capabilities: { tools: {} } } } });
  });

  it("offers its newest version to an unknown one", async () => {
    const { tools } = setup();
    const reply = (await handleMessage({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "1999-01-01" } }, tools)) as any;
    expect(reply.body.result.protocolVersion).toBe("2025-11-25");
  });

  it("accepts notifications without a reply", async () => {
    const { tools } = setup();
    expect(await handleMessage({ jsonrpc: "2.0", method: "notifications/initialized" }, tools)).toEqual({ kind: "accepted" });
  });

  it("lists exactly the seven tools", async () => {
    const { tools } = setup();
    const reply = (await handleMessage({ jsonrpc: "2.0", id: "a", method: "tools/list" }, tools)) as any;
    expect(reply.body.result.tools.map((t: any) => t.name).sort()).toEqual(
      ["cancel_todo", "create_todo", "delete_todo", "get_todo", "list_spaces", "list_todos", "update_todo"],
    );
  });

  it("refuses batches without creating anything", async () => {
    const { tools, cloud } = setup();
    const one = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "create_todo", arguments: { title: "One" } } };
    const reply = (await handleMessage([one, one], tools)) as any;
    expect(reply.body.error.code).toBe(-32600);
    expect(cloud.todoCount()).toBe(0);
  });

  it("reports unknown methods and tools as protocol errors", async () => {
    const { tools } = setup();
    expect(((await handleMessage({ jsonrpc: "2.0", id: 1, method: "resources/list" }, tools)) as any).body.error.code).toBe(-32601);
    expect(((await handleMessage({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "update_todos" } }, tools)) as any).body.error.code).toBe(-32602);
  });

  it("gives create_todo no array or object parameters", () => {
    const create = toolDefinitions.find((tool) => tool.name === "create_todo")!;
    const types = Object.values(create.inputSchema.properties).map((p: any) => p.type);
    expect(types).not.toContain("array");
    expect(types).not.toContain("object");
    expect(create.inputSchema.additionalProperties).toBe(false);
  });
});

describe("reading", () => {
  it("returns every field, resolving spaces, parents and reminders", async () => {
    const { cloud, call } = setup();
    const home = cloud.addSpace("Home");
    const kitchen = cloud.addTodo({ title: "Kitchen", isProject: true, space: home.recordName });
    const due = fromZoned(2026, 11, 20, 0, 0, 0, TZ);
    const paint = cloud.addTodo({ title: "Paint", notes: "Eggshell", space: home.recordName, parent: kitchen.recordName, due });
    cloud.addReminder(paint.recordName);

    const { isError, output } = await call("list_todos", { query: "paint" });
    expect(isError).toBe(false);
    expect(output.total).toBe(1);
    const row = output.todos[0];
    expect(row).toMatchObject({
      id: paint.id,
      notes: "Eggshell",
      due: "2026-11-20",
      due_has_time: false,
      space: { id: home.id, name: "Home" },
      parent: { id: kitchen.id, title: "Kitchen", is_project: true },
      state: "open",
      color: "#336699",
      created_by_claude: false,
    });
    expect(row.reminders).toHaveLength(1);
    expect(output.as_of).toBe("2026-11-11T10:00:00-07:00");
  });

  it("reads relationships stored as references too", async () => {
    const { cloud, call } = setup("REFERENCE");
    const project = cloud.addTodo({ title: "Trip", isProject: true });
    cloud.addTodo({ title: "Pack", parent: project.recordName });
    const { output } = await call("get_todo", { id: project.id });
    expect(output.todo.subtasks.map((s: any) => s.title)).toEqual(["Pack"]);
  });

  it("hides resolved work unless asked, and keeps the logbook", async () => {
    const { cloud, call } = setup();
    cloud.addTodo({ title: "Done", state: "completed", resolvedAt: NOW - 1000 });
    cloud.addTodo({ title: "Open" });
    expect((await call("list_todos")).output.total).toBe(1);
    expect((await call("list_todos", { include_resolved: true })).output.total).toBe(2);
    expect((await call("list_todos", { list: "logbook" })).output.todos[0].title).toBe("Done");
  });

  it("builds today from the user's day, with overdue work", async () => {
    const { cloud, call } = setup();
    cloud.addTodo({ title: "Today", scheduled: fromZoned(2026, 11, 11, 0, 0, 0, TZ), bucket: "anytime" });
    cloud.addTodo({ title: "Late", due: fromZoned(2026, 11, 9, 0, 0, 0, TZ), bucket: "anytime" });
    cloud.addTodo({ title: "Tomorrow", scheduled: fromZoned(2026, 11, 12, 0, 0, 0, TZ), bucket: "anytime" });
    // 23:30 tonight in Denver is already the 12th in UTC; it is still today.
    cloud.addTodo({ title: "Tonight", scheduled: fromZoned(2026, 11, 11, 23, 30, 0, TZ), bucket: "anytime" });

    const today = (await call("list_todos", { list: "today" })).output.todos.map((t: any) => t.title).sort();
    expect(today).toEqual(["Late", "Today", "Tonight"]);
    const tomorrow = (await call("list_todos", { list: "tomorrow" })).output.todos.map((t: any) => t.title);
    expect(tomorrow).toEqual(["Tomorrow"]);
    const overdue = (await call("list_todos", { list: "overdue" })).output.todos;
    expect(overdue.map((t: any) => t.title)).toEqual(["Late"]);
    expect(overdue[0].is_overdue).toBe(true);
  });

  it("pages", async () => {
    const { cloud, call } = setup();
    for (let i = 0; i < 5; i++) cloud.addTodo({ title: `Item ${i}`, sortIndex: i });
    const page = (await call("list_todos", { limit: 2, offset: 4 })).output;
    expect(page.count).toBe(1);
    expect(page.has_more).toBe(false);
    expect((await call("list_todos", { limit: 2 })).output.has_more).toBe(true);
  });

  it("rejects two scopes at once", async () => {
    const { cloud, call } = setup();
    const space = cloud.addSpace("Work");
    expect((await call("list_todos", { list: "inbox", space_id: space.id })).isError).toBe(true);
  });

  it("gets a to-do with subtasks and ancestors", async () => {
    const { cloud, call } = setup();
    const trip = cloud.addTodo({ title: "Trip", isProject: true });
    const pack = cloud.addTodo({ title: "Pack", parent: trip.recordName });
    cloud.addTodo({ title: "Socks", parent: pack.recordName });
    const { output } = await call("get_todo", { id: pack.id.toLowerCase() });
    expect(output.todo.subtasks[0].title).toBe("Socks");
    expect(output.todo.ancestors[0].title).toBe("Trip");
  });

  it("lists spaces with their projects", async () => {
    const { cloud, call } = setup();
    const work = cloud.addSpace("Work");
    cloud.addTodo({ title: "Launch", isProject: true, space: work.recordName });
    cloud.addTodo({ title: "Loose", isProject: true });
    const { output } = await call("list_spaces");
    expect(output.spaces[0].name).toBe("Work");
    expect(output.spaces[0].projects[0].title).toBe("Launch");
    expect(output.projects_without_space[0].title).toBe("Loose");
  });

  it("reads notes the mirror moved into an asset", async () => {
    const { cloud, call } = setup();
    const todo = cloud.addTodo({ title: "Essay" });
    const record = cloud.records.get(todo.recordName)!;
    delete record.fields!.CD_notes;
    record.fields!.CD_notes_ckAsset = { value: { downloadURL: "https://example.invalid/${f}" }, type: "ASSETID" };
    expect((await call("get_todo", { id: todo.id })).output.todo.notes).toBe("long notes from an asset");
  });
});

describe("creating", () => {
  it("writes one record shaped like the mirror's, and records it as Claude's", async () => {
    const { cloud, call } = setup();
    const { isError, output, text } = await call("create_todo", {
      title: "  Call the plumber  ",
      notes: "Leak under sink",
      scheduled: "2026-11-12T15:30",
      due: "2026-11-14",
      duration_minutes: 30,
    });
    expect(isError, text).toBe(false);
    expect(cloud.writes).toHaveLength(1);
    const fields = cloud.writes[0]!.fields!;
    expect(cloud.writes[0]!.recordType).toBe("CD_Todo");
    expect(fields.CD_entityName).toEqual({ value: "Todo", type: "STRING" });
    expect(fields.CD_title!.value).toBe("Call the plumber");
    expect(fields.CD_assignedDate).toEqual({ value: fromZoned(2026, 11, 12, 15, 30, 0, TZ), type: "TIMESTAMP" });
    expect(fields.CD_assignedHasTime).toEqual({ value: 1, type: "INT64" });
    expect(fields.CD_dueDate!.value).toBe(fromZoned(2026, 11, 14, 0, 0, 0, TZ));
    expect(fields.CD_dueHasTime!.value).toBe(0);
    expect(fields.CD_duration).toEqual({ value: 1800, type: "DOUBLE" });
    expect(fields.CD_bucketRaw!.value).toBe("anytime");
    expect(fields.CD_isNew!.value).toBe(1);
    expect(fields.CD_stateRaw!.value).toBe("open");
    expect(fields.CD_space).toBeUndefined();

    expect(output.created).toMatchObject({
      title: "Call the plumber",
      scheduled: "2026-11-12T15:30:00-07:00",
      due: "2026-11-14",
      duration_minutes: 30,
      created_by_claude: true,
      is_new: true,
    });
    expect(cloud.created.has(output.created.id)).toBe(true);
  });

  it("rejects bulk-shaped arguments without writing", async () => {
    const { cloud, call } = setup();
    const result = await call("create_todo", { title: "First", todos: [{ title: "Second" }, { title: "Third" }] });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("todos");
    expect(cloud.writes).toHaveLength(0);
  });

  it("rejects bad input without writing", async () => {
    const { cloud, call } = setup();
    for (const args of [
      { title: "   " },
      { title: "A", due: "next tuesday" },
      { title: "A", due: "2026-02-30" },
      { title: "A", scheduled: "2026-11-12", week: "this_week" },
      { title: ["A"] },
      { title: "A", duration_minutes: 2.5 },
    ]) {
      expect((await call("create_todo", args)).isError, JSON.stringify(args)).toBe(true);
    }
    expect(cloud.writes).toHaveLength(0);
  });

  it("files a subtask in its parent's space and after its siblings", async () => {
    const { cloud, call } = setup();
    const home = cloud.addSpace("Home");
    const garden = cloud.addTodo({ title: "Garden", isProject: true, space: home.recordName });
    cloud.addTodo({ title: "Water", parent: garden.recordName, space: home.recordName, sortIndex: 4 });

    const result = await call("create_todo", { title: "Weed", parent_id: garden.id });
    expect(result.isError, result.text).toBe(false);
    const fields = cloud.writes[0]!.fields!;
    expect(fields.CD_parent).toEqual({ value: garden.recordName, type: "STRING" });
    expect(fields.CD_space).toEqual({ value: home.recordName, type: "STRING" });
    expect(fields.CD_bucketRaw!.value).toBe("space");
    expect(fields.CD_sortIndex!.value).toBe(5);

    const work = cloud.addSpace("Work");
    expect((await call("create_todo", { title: "Mow", parent_id: garden.id, space_id: work.id })).isError).toBe(true);
    expect((await call("create_todo", { title: "Sub", parent_id: garden.id, is_project: true })).isError).toBe(true);
  });

  it("writes relationships as references when the mirror does", async () => {
    const { cloud, call } = setup("REFERENCE");
    const project = cloud.addTodo({ title: "Trip", isProject: true });
    cloud.addTodo({ title: "Existing", parent: project.recordName });
    await call("create_todo", { title: "Pack", parent_id: project.id });
    expect(cloud.writes[0]!.fields!.CD_parent).toEqual({ value: { recordName: project.recordName, action: "NONE" }, type: "REFERENCE" });
  });

  it("plans for a week, anchored to the week's first day", async () => {
    const { cloud, call } = setup();
    const { output } = await call("create_todo", { title: "Plan", week: "next_week" });
    expect(output.created.week).toEqual({ starts: "2026-11-15", schedule: "next_week" });
    expect(cloud.writes[0]!.fields!.CD_weekAnchor!.value).toBe(fromZoned(2026, 11, 15, 0, 0, 0, TZ));
    expect(cloud.writes[0]!.fields!.CD_assignedDate).toBeUndefined();
  });

  it("lands in the Inbox with nothing set", async () => {
    const { cloud, call } = setup();
    await call("create_todo", { title: "Think" });
    expect(cloud.writes[0]!.fields!.CD_bucketRaw!.value).toBe("inbox");
  });
});

describe("cancelling", () => {
  const stateOf = (cloud: FakeCloudKit, recordName: string) => cloud.records.get(recordName)!.fields!.CD_stateRaw!.value;

  it("marks what Claude created as cancelled, and keeps it", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Temporary" })).output.created.id;
    const recordName = cloud.writes[0]!.recordName;
    const result = await call("cancel_todo", { id });
    expect(result.isError, result.text).toBe(false);
    expect(result.output.cancelled).toMatchObject({ id, state: "cancelled", is_resolved: true });
    expect(cloud.todoCount()).toBe(1);
    expect(stateOf(cloud, recordName)).toBe("cancelled");
    expect(cloud.records.get(recordName)!.fields!.CD_resolvedAt).toEqual({ value: NOW, type: "TIMESTAMP" });
  });

  it("changes only the state, resolved and modified times", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Temporary", notes: "keep me" })).output.created.id;
    await call("cancel_todo", { id });
    expect(Object.keys(cloud.updates[0]!.fields).sort()).toEqual(["CD_modifiedAt", "CD_resolvedAt", "CD_stateRaw"]);
    expect(cloud.records.get(cloud.writes[0]!.recordName)!.fields!.CD_notes!.value).toBe("keep me");
  });

  it("then shows it in the Logbook", async () => {
    const { call } = setup();
    const id = (await call("create_todo", { title: "Temporary" })).output.created.id;
    await call("cancel_todo", { id });
    const logbook = (await call("list_todos", { list: "logbook" })).output.todos;
    expect(logbook.map((t: any) => t.id)).toEqual([id]);
  });

  it("refuses the user's to-dos", async () => {
    const { cloud, call } = setup();
    const mine = cloud.addTodo({ title: "My important thing" });
    const result = await call("cancel_todo", { id: mine.id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("not created by Claude");
    expect(cloud.updates).toHaveLength(0);
    expect(stateOf(cloud, mine.recordName)).toBe("open");
  });

  it("is a no-op on a to-do already cancelled", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Twice" })).output.created.id;
    await call("cancel_todo", { id });
    const again = await call("cancel_todo", { id });
    expect(again.isError).toBe(false);
    expect(again.output.already_cancelled).toBe(true);
    expect(cloud.updates).toHaveLength(1);
  });

  it("leaves a completed to-do completed", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Done" })).output.created.id;
    cloud.edit(cloud.writes[0]!.recordName, { CD_stateRaw: { value: "completed", type: "STRING" } });
    const result = await call("cancel_todo", { id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("already completed");
    expect(cloud.updates).toHaveLength(0);
  });

  it("refuses while the user's subtask is open, and allows it once resolved", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Claude's project", is_project: true })).output.created.id;
    const sub = cloud.addTodo({ title: "User's subtask", parent: cloud.writes[0]!.recordName });
    const blocked = await call("cancel_todo", { id });
    expect(blocked.isError).toBe(true);
    expect(blocked.text).toContain("added by the user");
    expect(cloud.updates).toHaveLength(0);
    cloud.edit(sub.recordName, { CD_stateRaw: { value: "completed", type: "STRING" } });
    expect((await call("cancel_todo", { id })).isError).toBe(false);
    expect(stateOf(cloud, sub.recordName)).toBe("completed");
  });

  it("asks for Claude's own subtasks to go first, and never cascades", async () => {
    const { cloud, call } = setup();
    const parent = (await call("create_todo", { title: "Parent" })).output.created.id;
    const child = (await call("create_todo", { title: "Child", parent_id: parent })).output.created.id;
    const first = await call("cancel_todo", { id: parent });
    expect(first.isError).toBe(true);
    expect(first.text).toContain("Cancel them first");
    expect(cloud.updates).toHaveLength(0);
    expect((await call("cancel_todo", { id: child })).isError).toBe(false);
    expect((await call("cancel_todo", { id: parent })).isError).toBe(false);
    expect(cloud.updates).toHaveLength(2);
  });

  it("does not let reminders block it", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Remind me" })).output.created.id;
    cloud.addReminder(cloud.writes[0]!.recordName);
    expect((await call("cancel_todo", { id })).isError).toBe(false);
  });

  it("refuses a repeating to-do", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Weekly" })).output.created.id;
    cloud.edit(cloud.writes[0]!.recordName, { CD_recurrenceModeRaw: { value: "fixed", type: "STRING" } });
    const result = await call("cancel_todo", { id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("repeats");
  });

  it("re-reads and re-checks when a device changed the to-do mid-call", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Racy" })).output.created.id;
    const recordName = cloud.writes[0]!.recordName;
    // The user files a subtask under it on a device, which also moves its version.
    cloud.beforeNextUpdate = () => {
      cloud.addTodo({ title: "User's new subtask", parent: recordName });
      cloud.edit(recordName, {});
    };
    const result = await call("cancel_todo", { id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("added by the user");
    expect(stateOf(cloud, recordName)).toBe("open");
  });

  it("retries a conflict that leaves the rules satisfied", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Renamed meanwhile" })).output.created.id;
    const recordName = cloud.writes[0]!.recordName;
    cloud.beforeNextUpdate = () => cloud.edit(recordName, { CD_title: { value: "Renamed", type: "STRING" } });
    const result = await call("cancel_todo", { id });
    expect(result.isError, result.text).toBe(false);
    expect(cloud.records.get(recordName)!.fields!.CD_title!.value).toBe("Renamed");
    expect(stateOf(cloud, recordName)).toBe("cancelled");
  });
});

/** What a device writes when the user makes an edit: the change, and a later modification time. */
const DEVICE_TIME = { value: NOW + 60_000, type: "TIMESTAMP" };

/** A to-do Claude just created, with its record name. */
async function claudes(args: Record<string, unknown> = {}, relationshipType: "STRING" | "REFERENCE" = "STRING") {
  const env = setup(relationshipType);
  const created = await env.call("create_todo", { title: "Claude's", ...args });
  if (created.isError) throw new Error(created.text);
  const recordName = env.cloud.writes[0]!.recordName;
  const id = created.output.created.id as string;
  return { ...env, id, recordName, field: (name: string) => env.cloud.records.get(recordName)?.fields?.[`CD_${name}`]?.value };
}

describe("whose to-do it is", () => {
  const editable = async (env: Awaited<ReturnType<typeof claudes>>) =>
    (await env.call("get_todo", { id: env.id })).output.todo.editable_by_claude;

  it("starts as Claude's, and stays so across Claude's own changes", async () => {
    const env = await claudes({ notes: "Some notes", due: "2026-11-20", duration_minutes: 45 });
    expect(await editable(env)).toBe(true);
    for (const change of [{ title: "Renamed" }, { due: null }, { week: "next_week" }, { state: "completed" }, { state: "open" }]) {
      const result = await env.call("update_todo", { id: env.id, ...change });
      expect(result.isError, result.text).toBe(false);
      expect(result.output.updated.editable_by_claude).toBe(true);
      expect(await editable(env), JSON.stringify(change)).toBe(true);
    }
    expect((await env.call("cancel_todo", { id: env.id })).isError).toBe(false);
    expect(await editable(env)).toBe(true);
  });

  it("is never Claude's when the user made it", async () => {
    const { cloud, call } = setup();
    const mine = cloud.addTodo({ title: "Mine" });
    expect((await call("get_todo", { id: mine.id })).output.todo.editable_by_claude).toBe(false);
    for (const [tool, args] of [["update_todo", { title: "Hijacked" }], ["delete_todo", {}]] as const) {
      const result = await call(tool, { id: mine.id, ...args });
      expect(result.isError).toBe(true);
      expect(result.text).toContain("not created by Claude");
    }
    expect(cloud.updates).toHaveLength(0);
    expect(cloud.deletes).toHaveLength(0);
  });

  it.each([
    ["renames it", { CD_title: { value: "Mine now", type: "STRING" }, CD_modifiedAt: DEVICE_TIME }],
    // Some of the app's editors save without moving the modification time.
    ["renames it, leaving the modification time", { CD_title: { value: "Mine now", type: "STRING" } }],
    ["colors it, leaving the modification time", { CD_colorHex: { value: "#FF0000", type: "STRING" } }],
    ["completes it", { CD_stateRaw: { value: "completed", type: "STRING" }, CD_modifiedAt: DEVICE_TIME }],
    ["makes it repeat", { CD_recurrenceModeRaw: { value: "fixed", type: "STRING" } }],
  ])("becomes the user's once the app %s", async (_, fields) => {
    const env = await claudes();
    env.cloud.edit(env.recordName, fields);
    expect(await editable(env)).toBe(false);
    for (const [tool, args] of [["update_todo", { title: "Overwritten" }], ["delete_todo", {}]] as const) {
      const result = await env.call(tool, { id: env.id, ...args });
      expect(result.isError).toBe(true);
      expect(result.text).toContain("the app has changed it");
    }
    expect(env.cloud.updates).toHaveLength(0);
    expect(env.cloud.todoCount()).toBe(1);
  });

  it("becomes the user's once they add a reminder", async () => {
    const env = await claudes();
    env.cloud.addReminder(env.recordName);
    expect(await editable(env)).toBe(false);
    expect((await env.call("delete_todo", { id: env.id })).isError).toBe(true);
  });

  it("stays Claude's when the user only looks at it or drags its list around", async () => {
    const env = await claudes({ due: "2026-11-20" });
    env.cloud.edit(env.recordName, {
      CD_isNew: { value: 0, type: "INT64" },
      CD_lastViewedPlacement: { value: "anytime|due:1", type: "STRING" },
      CD_notesSummary: { value: "A summary", type: "STRING" },
      CD_sortIndex: { value: 7, type: "INT64" },
      // A date back from a device, a rounding error away.
      CD_dueDate: { value: (env.field("dueDate") as number) + 1, type: "TIMESTAMP" },
    });
    expect(await editable(env)).toBe(true);
    expect((await env.call("update_todo", { id: env.id, title: "Still mine" })).isError).toBe(false);
  });

  it("is Claude's again once the user undoes what they did", async () => {
    const env = await claudes({ notes: "Notes", scheduled: "2026-11-12T15:30" });
    const before = structuredClone(env.cloud.records.get(env.recordName)!.fields!);
    env.cloud.edit(env.recordName, {
      CD_stateRaw: { value: "completed", type: "STRING" }, CD_resolvedAt: DEVICE_TIME, CD_modifiedAt: DEVICE_TIME,
    });
    expect(await editable(env)).toBe(false);
    // The app's undo: every field as it was, and a new modification time.
    env.cloud.edit(env.recordName, {
      CD_stateRaw: before.CD_stateRaw!, CD_resolvedAt: { value: null, type: "TIMESTAMP" },
      CD_modifiedAt: { value: NOW + 90_000, type: "TIMESTAMP" },
    });
    expect(await editable(env)).toBe(true);
    const result = await env.call("update_todo", { id: env.id, title: "Still Claude's" });
    expect(result.isError, result.text).toBe(false);
    expect((await env.call("delete_todo", { id: env.id })).isError).toBe(false);
  });

  it("is Claude's again after an undone move", async () => {
    const env = await claudes();
    const home = env.cloud.addSpace("Home");
    env.cloud.edit(env.recordName, { CD_space: { value: home.recordName, type: "STRING" }, CD_bucketRaw: { value: "space", type: "STRING" } });
    expect(await editable(env)).toBe(false);
    env.cloud.edit(env.recordName, { CD_space: { value: null, type: "STRING" }, CD_bucketRaw: { value: "inbox", type: "STRING" }, CD_modifiedAt: DEVICE_TIME });
    expect(await editable(env)).toBe(true);
  });

  it.each(["STRING", "REFERENCE"] as const)("is Claude's again after an undone delete, subtasks and all (%s)", async (relationshipType) => {
    const env = await claudes({ is_project: true }, relationshipType);
    const child = (await env.call("create_todo", { title: "Child", parent_id: env.id })).output.created.id;
    // Undo brings both back with the same uuid, as new records; the child
    // then points at its parent's new name.
    const [parentRecord, childRecord] = env.cloud.writes.map((write) => env.cloud.records.get(write.recordName)!);
    env.cloud.records.clear();
    const restore = (record: typeof parentRecord, recordName: string, fields = {}) =>
      env.cloud.records.set(recordName, {
        ...record!, recordName, recordChangeTag: `restored-${recordName}`,
        fields: { ...record!.fields, CD_modifiedAt: DEVICE_TIME, CD_isNew: { value: 0, type: "INT64" }, ...fields },
      });
    restore(parentRecord, "restored-parent");
    restore(childRecord, "restored-child", {
      CD_parent: relationshipType === "REFERENCE"
        ? { value: { recordName: "restored-parent", action: "NONE" }, type: "REFERENCE" }
        : { value: "restored-parent", type: "STRING" },
    });
    expect(await editable(env)).toBe(true);
    expect((await env.call("get_todo", { id: child })).output.todo).toMatchObject({ editable_by_claude: true, parent: { id: env.id } });
    expect((await env.call("delete_todo", { id: child })).isError).toBe(false);
    expect((await env.call("delete_todo", { id: env.id })).isError).toBe(false);
  });

  it("is the user's when they change Claude's own edit back", async () => {
    const env = await claudes();
    await env.call("update_todo", { id: env.id, title: "Claude's better idea" });
    expect(await editable(env)).toBe(true);
    env.cloud.edit(env.recordName, { CD_title: { value: "Claude's", type: "STRING" }, CD_modifiedAt: DEVICE_TIME });
    expect(await editable(env)).toBe(false);
    expect((await env.call("update_todo", { id: env.id, title: "Claude's better idea" })).isError).toBe(true);
  });

  it("is the user's when what it was filed under is gone", async () => {
    const env = await claudes({ is_project: true });
    const child = (await env.call("create_todo", { title: "Child", parent_id: env.id })).output.created.id;
    env.cloud.records.delete(env.recordName);
    expect((await env.call("get_todo", { id: child })).output.todo.editable_by_claude).toBe(false);
  });

  it("stays the user's after Claude cancels it", async () => {
    const env = await claudes();
    env.cloud.edit(env.recordName, { CD_title: { value: "Mine now", type: "STRING" }, CD_modifiedAt: DEVICE_TIME });
    expect((await env.call("cancel_todo", { id: env.id })).isError).toBe(false);
    expect(await editable(env)).toBe(false);
    expect((await env.call("delete_todo", { id: env.id })).isError).toBe(true);
    expect(env.field("title")).toBe("Mine now");
  });

  it("adopts an older to-do that shows no edits, and tracks it from then on", async () => {
    const env = await claudes();
    env.cloud.written.clear();
    expect(await editable(env)).toBe(true);
    expect(env.cloud.written.has(env.id)).toBe(true);
    env.cloud.edit(env.recordName, { CD_colorHex: { value: "#FF0000", type: "STRING" } });
    expect(await editable(env)).toBe(false);
  });

  it("never adopts the user's own, or an older one with a reminder or already resolved", async () => {
    const env = await claudes();
    const mine = env.cloud.addTodo({ title: "Mine" });
    env.cloud.written.clear();
    env.cloud.addReminder(env.recordName);
    expect(await editable(env)).toBe(false);
    expect((await env.call("get_todo", { id: mine.id })).output.todo.editable_by_claude).toBe(false);

    const done = await claudes();
    done.cloud.written.clear();
    done.cloud.edit(done.recordName, { CD_stateRaw: { value: "completed", type: "STRING" } });
    expect(await editable(done)).toBe(false);
    expect(env.cloud.written.size + done.cloud.written.size).toBe(0);
  });

  it("counts an older to-do modified since it was created as edited", async () => {
    const env = await claudes();
    env.cloud.written.clear();
    env.cloud.edit(env.recordName, { CD_modifiedAt: DEVICE_TIME });
    expect(await editable(env)).toBe(false);
    const result = await env.call("delete_todo", { id: env.id });
    expect(result.text).toContain("before the server kept track");
    expect((await env.call("cancel_todo", { id: env.id })).isError).toBe(false);
  });

  it("survives a write whose response was lost", async () => {
    const env = await claudes();
    const update = env.cloud.updateRecord.bind(env.cloud);
    env.cloud.updateRecord = async (...args) => {
      await update(...args);
      throw new Error("connection lost");
    };
    expect((await env.call("update_todo", { id: env.id, title: "Landed" })).isError).toBe(true);
    env.cloud.updateRecord = update;
    expect(env.field("title")).toBe("Landed");
    expect(await editable(env)).toBe(true);
  });
});

describe("editing", () => {
  it("sends only what changed", async () => {
    const env = await claudes({ notes: "Keep me", due: "2026-11-20" });
    const result = await env.call("update_todo", { id: env.id, title: "  Better title " });
    expect(result.isError, result.text).toBe(false);
    expect(Object.keys(env.cloud.updates[0]!.fields).sort()).toEqual(["CD_modifiedAt", "CD_title"]);
    expect(result.output.updated).toMatchObject({ title: "Better title", notes: "Keep me", due: "2026-11-20" });
  });

  it("clears with null, and refiles as the app does", async () => {
    const env = await claudes({ notes: "Old", scheduled: "2026-11-12T15:30", due: "2026-11-14", duration_minutes: 30 });
    env.cloud.edit(env.recordName, { CD_isNew: { value: 0, type: "INT64" } });
    const result = await env.call("update_todo", { id: env.id, notes: null, scheduled: null, due: null, duration_minutes: null });
    expect(result.isError, result.text).toBe(false);
    expect(env.cloud.updates[0]!.fields.CD_assignedDate).toEqual({ value: null, type: "TIMESTAMP" });
    expect(result.output.updated).toMatchObject({
      notes: "", scheduled: null, scheduled_has_time: false, due: null, duration_minutes: null, bucket: "inbox", is_new: true,
    });
    const read = (await env.call("get_todo", { id: env.id })).output.todo;
    expect(read).toMatchObject({ notes: "", scheduled: null, due: null, duration_minutes: null, bucket: "inbox" });
  });

  it("swaps a day for a week and back", async () => {
    const env = await claudes({ scheduled: "2026-11-12T15:30" });
    const week = (await env.call("update_todo", { id: env.id, week: "next_week" })).output.updated;
    expect(week).toMatchObject({ scheduled: null, scheduled_has_time: false, week: { schedule: "next_week" } });
    const day = (await env.call("update_todo", { id: env.id, scheduled: "2026-11-13" })).output.updated;
    expect(day).toMatchObject({ scheduled: "2026-11-13", week: null });
    expect((await env.call("update_todo", { id: env.id, scheduled: "2026-11-13", week: "this_week" })).isError).toBe(true);
  });

  it("completes and reopens, keeping the resolved time in step", async () => {
    const env = await claudes();
    expect((await env.call("update_todo", { id: env.id, state: "completed" })).output.updated.is_resolved).toBe(true);
    expect(env.field("resolvedAt")).toBe(NOW);
    await env.call("update_todo", { id: env.id, state: "started" });
    expect(env.field("resolvedAt")).toBeUndefined();
    expect(env.field("stateRaw")).toBe("started");
  });

  it("will not complete over an open subtask", async () => {
    const env = await claudes();
    env.cloud.addTodo({ title: "User's subtask", parent: env.recordName });
    const result = await env.call("update_todo", { id: env.id, state: "completed" });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("added by the user");
    expect((await env.call("update_todo", { id: env.id, title: "Fine" })).isError).toBe(false);
  });

  it.each(["STRING", "REFERENCE"] as const)("moves between parents and spaces (%s)", async (relationshipType) => {
    const env = await claudes({}, relationshipType);
    const home = env.cloud.addSpace("Home");
    const work = env.cloud.addSpace("Work");
    const garden = env.cloud.addTodo({ title: "Garden", isProject: true, space: home.recordName });
    env.cloud.addTodo({ title: "Water", parent: garden.recordName, space: home.recordName, sortIndex: 4 });

    const nested = await env.call("update_todo", { id: env.id, parent_id: garden.id });
    expect(nested.output.updated).toMatchObject({ parent: { title: "Garden" }, space: { name: "Home" }, bucket: "space", sort_index: 5 });
    expect((await env.call("update_todo", { id: env.id, space_id: null })).isError).toBe(true);

    const moved = await env.call("update_todo", { id: env.id, space_id: work.id });
    expect(moved.output.updated).toMatchObject({ parent: null, space: { name: "Work" } });
    expect(env.field("parent")).toBeUndefined();

    const loose = await env.call("update_todo", { id: env.id, space_id: null });
    expect(loose.output.updated).toMatchObject({ parent: null, space: null, bucket: "inbox" });
    expect((await env.call("get_todo", { id: env.id })).output.todo.editable_by_claude).toBe(true);
  });

  it("keeps projects out of parents and to-dos out of themselves", async () => {
    const env = await claudes();
    const child = (await env.call("create_todo", { title: "Child", parent_id: env.id })).output.created.id;
    expect((await env.call("update_todo", { id: env.id, parent_id: env.id })).text).toContain("inside itself");
    expect((await env.call("update_todo", { id: env.id, parent_id: child })).text).toContain("inside itself");
    const promoted = await env.call("update_todo", { id: child, is_project: true });
    expect(promoted.output.updated).toMatchObject({ is_project: true, parent: null });
    expect((await env.call("update_todo", { id: child, parent_id: env.id })).text).toContain("is a project");
  });

  it("clears the asset when it rewrites notes the mirror had moved out", async () => {
    const env = await claudes({ notes: "long notes from an asset" });
    env.cloud.edit(env.recordName, {
      CD_notes: { value: null, type: "STRING" },
      CD_notes_ckAsset: { value: { downloadURL: "https://example.invalid/${f}" }, type: "ASSETID" },
    });
    const result = await env.call("update_todo", { id: env.id, notes: "Short" });
    expect(result.isError, result.text).toBe(false);
    expect(env.field("notes_ckAsset")).toBeUndefined();
    expect((await env.call("get_todo", { id: env.id })).output.todo).toMatchObject({ notes: "Short", editable_by_claude: true });
  });

  it("rejects bad input without writing", async () => {
    const env = await claudes();
    for (const args of [
      {}, { title: " " }, { title: null }, { state: "done" }, { state: null }, { is_project: null }, { due: "soon" },
      { week: "someday" }, { color: "#FF0000" }, { todos: [] }, { parent_id: crypto.randomUUID() }, { space_id: crypto.randomUUID() },
    ]) {
      expect((await env.call("update_todo", { id: env.id, ...args })).isError, JSON.stringify(args)).toBe(true);
    }
    expect(env.cloud.updates).toHaveLength(0);
  });

  it("refuses when the user edits it between the read and the write", async () => {
    const env = await claudes();
    env.cloud.beforeNextUpdate = () =>
      env.cloud.edit(env.recordName, { CD_title: { value: "User's words", type: "STRING" }, CD_modifiedAt: DEVICE_TIME });
    const result = await env.call("update_todo", { id: env.id, title: "Claude's words" });
    expect(result.isError).toBe(true);
    expect(env.field("title")).toBe("User's words");
  });

  it("tries again when the user only looked at it in between", async () => {
    const env = await claudes();
    env.cloud.beforeNextUpdate = () => env.cloud.edit(env.recordName, { CD_isNew: { value: 0, type: "INT64" } });
    expect((await env.call("update_todo", { id: env.id, title: "Second try" })).isError).toBe(false);
    expect(env.field("title")).toBe("Second try");
  });
});

describe("deleting", () => {
  it("removes a to-do only Claude has touched, and forgets it", async () => {
    const env = await claudes();
    const result = await env.call("delete_todo", { id: env.id });
    expect(result.isError, result.text).toBe(false);
    expect(result.output.deleted).toMatchObject({ id: env.id, title: "Claude's" });
    expect(env.cloud.deletes).toEqual([env.recordName]);
    expect(env.cloud.created.size + env.cloud.written.size).toBe(0);
    expect((await env.call("delete_todo", { id: env.id })).text).toContain("No to-do has the id");
  });

  it("never takes subtasks with it", async () => {
    const env = await claudes();
    const child = (await env.call("create_todo", { title: "Child", parent_id: env.id })).output.created.id;
    expect((await env.call("delete_todo", { id: env.id })).text).toContain("one at a time");
    // Resolved ones count too: the app would delete them along with it.
    const users = env.cloud.addTodo({ title: "User's", parent: env.recordName, state: "completed" });
    expect((await env.call("delete_todo", { id: child })).isError).toBe(false);
    expect((await env.call("delete_todo", { id: env.id })).text).toContain("the user's");
    expect(env.cloud.records.has(users.recordName)).toBe(true);
    expect(env.cloud.records.has(env.recordName)).toBe(true);
  });

  it("refuses when the user edits it between the read and the delete", async () => {
    const env = await claudes();
    env.cloud.beforeNextUpdate = () =>
      env.cloud.edit(env.recordName, { CD_notes: { value: "Important", type: "STRING" }, CD_modifiedAt: DEVICE_TIME });
    expect((await env.call("delete_todo", { id: env.id })).isError).toBe(true);
    expect(env.cloud.todoCount()).toBe(1);
  });
});
