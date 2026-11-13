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

  it("lists exactly the five tools", async () => {
    const { tools } = setup();
    const reply = (await handleMessage({ jsonrpc: "2.0", id: "a", method: "tools/list" }, tools)) as any;
    expect(reply.body.result.tools.map((t: any) => t.name).sort()).toEqual(
      ["create_todo", "delete_todo", "get_todo", "list_spaces", "list_todos"],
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
    expect(((await handleMessage({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "update_todo" } }, tools)) as any).body.error.code).toBe(-32602);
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

describe("deleting", () => {
  it("deletes what Claude created", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Temporary" })).output.created.id;
    const result = await call("delete_todo", { id });
    expect(result.isError, result.text).toBe(false);
    expect(cloud.todoCount()).toBe(0);
  });

  it("refuses the user's to-dos", async () => {
    const { cloud, call } = setup();
    const mine = cloud.addTodo({ title: "My important thing" });
    const result = await call("delete_todo", { id: mine.id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("not created by Claude");
    expect(cloud.deletes).toHaveLength(0);
  });

  it("refuses when the user added a subtask", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Claude's project", is_project: true })).output.created.id;
    const recordName = cloud.writes[0]!.recordName;
    cloud.addTodo({ title: "User's subtask", parent: recordName });
    const result = await call("delete_todo", { id });
    expect(result.isError).toBe(true);
    expect(result.text).toContain("did not create");
    expect(cloud.deletes).toHaveLength(0);
  });

  it("asks for Claude's own subtasks to go first, then allows the parent", async () => {
    const { cloud, call } = setup();
    const parent = (await call("create_todo", { title: "Parent" })).output.created.id;
    const child = (await call("create_todo", { title: "Child", parent_id: parent })).output.created.id;
    expect((await call("delete_todo", { id: parent })).isError).toBe(true);
    expect((await call("delete_todo", { id: child })).isError).toBe(false);
    expect((await call("delete_todo", { id: parent })).isError).toBe(false);
    expect(cloud.todoCount()).toBe(0);
  });

  it("refuses when the user added a reminder", async () => {
    const { cloud, call } = setup();
    const id = (await call("create_todo", { title: "Remind me" })).output.created.id;
    cloud.addReminder(cloud.writes[0]!.recordName);
    expect((await call("delete_todo", { id })).isError).toBe(true);
    expect(cloud.deletes).toHaveLength(0);
  });
});
