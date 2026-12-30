import { CloudKitConflictError, type TodoStoreBackend } from "./cloudkit";
import {
  DateInputError, addDays, dateString, dateTimeString, parseDateInput, startOfAnchoredWeek, startOfDay, startOfWeek,
} from "./dates";
import {
  type CKRecord, type FieldTypes, type Reminder, type Space, type Todo,
  RecordType, collectFieldTypes, decodeReminder, decodeSpace, decodeTodo, encodeCancellation, encodeNewTodo,
} from "./records";

// The tools Claude gets, and the rules they enforce.
//
// Four rules shape the surface, enforced here rather than left to the tool
// descriptions — a description is a request, this is the permission:
//
// * Reading is unrestricted: every to-do, with every field the app keeps.
// * Creating is one at a time. `create_todo` takes a single to-do and has no
//   array parameter, no subtask list, and rejects unknown arguments, so a
//   `"todos": [...]` smuggled in is an error rather than silently dropped.
//   The protocol layer refuses JSON-RPC batches for the same reason.
// * Nothing is ever deleted. There is no delete tool, and the CloudKit layer
//   has no delete operation, so no argument or bug can reach one.
// * Cancelling is limited to Claude's own work. `cancel_todo` consults the
//   record of what this server created and changes only the state, the way
//   the app's Cancel does. A cancelled to-do stays in the Logbook, where the
//   user can reopen it. It follows the app's rule that a to-do with open
//   subtasks cannot be resolved, and it never cascades: cancelling one to-do
//   changes one record.

export class ToolError extends Error {}

export interface ToolSettings {
  timeZone: string;
  weekStartsOnMonday: boolean;
  now?: () => number;
}

type Args = Record<string, unknown>;
type Json = unknown;

// MARK: - Definitions

const dateDescription =
  "A date as YYYY-MM-DD for a whole day, or an ISO 8601 date-time (YYYY-MM-DDTHH:MM, optionally with " +
  "seconds and a UTC offset) for a specific time. A date-time with no offset is read in the user's time zone.";

const idProperty = { type: "string", description: "A to-do's id (a UUID)." };

export const toolDefinitions = [
  {
    name: "list_todos",
    title: "List to-dos",
    description:
      "List to-dos with all of their metadata: state, schedule, due date, week plan, duration, space, " +
      "project or parent, subtasks, reminders, recurrence, color, timestamps, and whether Claude created it. " +
      "Projects are to-dos with is_project true. Pick one list, or one space or project, or neither for every to-do.",
    inputSchema: {
      type: "object",
      properties: {
        list: {
          type: "string",
          enum: ["all", "inbox", "today", "tomorrow", "this_week", "next_week", "anytime", "overdue", "logbook"],
          description:
            '"all" (the default) is every to-do. "inbox" is unfiled work. "today" is work scheduled or due ' +
            'today plus anything overdue; "tomorrow" likewise. "this_week"/"next_week" are work scheduled, due, ' +
            'or planned for that week. "anytime" is filed but undated work. "overdue" is open work past its ' +
            'deadline. "logbook" is completed and cancelled work, newest first.',
        },
        space_id: { type: "string", description: "Only to-dos in this space, including inside its projects." },
        project_id: { type: "string", description: "Only the to-dos directly inside this project." },
        query: { type: "string", description: "Only to-dos whose title or notes contain every word of this text." },
        include_resolved: { type: "boolean", description: "Include completed and cancelled to-dos. Defaults to false." },
        limit: { type: "integer", minimum: 1, maximum: 500, description: "Page size. Defaults to 100." },
        offset: { type: "integer", minimum: 0, description: "How many matching to-dos to skip. Defaults to 0." },
      },
      additionalProperties: false,
    },
    annotations: { readOnlyHint: true, openWorldHint: false },
  },
  {
    name: "get_todo",
    title: "Get a to-do",
    description: "Get one to-do with all of its metadata, its full subtask list, and the chain of parents above it.",
    inputSchema: { type: "object", properties: { id: idProperty }, required: ["id"], additionalProperties: false },
    annotations: { readOnlyHint: true, openWorldHint: false },
  },
  {
    name: "list_spaces",
    title: "List spaces and projects",
    description:
      "List the user's spaces and the projects in each, plus projects not in any space. " +
      "Use the ids as space_id or parent_id when creating a to-do.",
    inputSchema: {
      type: "object",
      properties: {
        include_resolved: { type: "boolean", description: "Include completed and cancelled projects. Defaults to false." },
      },
      additionalProperties: false,
    },
    annotations: { readOnlyHint: true, openWorldHint: false },
  },
  {
    name: "create_todo",
    title: "Create a to-do",
    description:
      "Create exactly one to-do. To add several, make one call per to-do — there is no bulk form. With no " +
      "date, week, space, or parent it lands in the Inbox. It reaches the user's devices through iCloud, " +
      "marked as new.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string", description: "The to-do's title. Markdown is allowed." },
        notes: { type: "string", description: "Longer notes. Markdown is allowed." },
        scheduled: { type: "string", description: `When to do it. ${dateDescription} Cannot be combined with week.` },
        week: {
          type: "string",
          enum: ["this_week", "next_week"],
          description: "Plan it for a week rather than a day. Cannot be combined with scheduled.",
        },
        due: { type: "string", description: `The deadline. ${dateDescription}` },
        duration_minutes: { type: "integer", minimum: 1, maximum: 1440, description: "How long the work takes, for the calendar." },
        space_id: { type: "string", description: "File it in this space." },
        parent_id: {
          type: "string",
          description: "Put it inside this project, or make it a subtask of this to-do. It then lives in the parent's space.",
        },
        is_project: { type: "boolean", description: "Create a project rather than a to-do. A project cannot have a parent." },
      },
      required: ["title"],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
  },
  {
    name: "cancel_todo",
    title: "Cancel a to-do Claude created",
    description:
      "Mark a to-do that Claude created through this server as cancelled. It is not deleted: it moves to the " +
      "Logbook, where the user can reopen it. To-dos the user made cannot be cancelled, so check " +
      "created_by_claude first. A to-do with open subtasks cannot be cancelled until they are resolved; cancel " +
      "Claude's own subtasks first, one at a time. Nothing can be deleted through this server.",
    inputSchema: { type: "object", properties: { id: idProperty }, required: ["id"], additionalProperties: false },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
  },
] as const;

export const toolNames = new Set<string>(toolDefinitions.map((tool) => tool.name));

// MARK: - The store, as read for one call

/** Every to-do, space and reminder, read once per tool call. */
class Snapshot {
  readonly todos: Todo[];
  readonly spaces: Space[];
  readonly reminders: Reminder[];
  readonly fieldTypes: FieldTypes;
  readonly createdByClaude: Set<string>;

  private readonly todoByRecord = new Map<string, Todo>();
  private readonly todoByID = new Map<string, Todo>();
  private readonly spaceByRecord = new Map<string, Space>();
  private readonly spaceByID = new Map<string, Space>();
  private readonly childrenByRecord = new Map<string, Todo[]>();
  private readonly remindersByTodo = new Map<string, Reminder[]>();

  constructor(records: CKRecord[], createdByClaude: Set<string>) {
    this.fieldTypes = collectFieldTypes(records);
    this.createdByClaude = createdByClaude;
    this.todos = [];
    this.spaces = [];
    this.reminders = [];

    for (const record of records) {
      if (record.recordType === RecordType.todo) {
        const todo = decodeTodo(record);
        if (todo) this.todos.push(todo);
      } else if (record.recordType === RecordType.space) {
        const space = decodeSpace(record);
        if (space) this.spaces.push(space);
      } else if (record.recordType === RecordType.reminder) {
        const reminder = decodeReminder(record);
        if (reminder) this.reminders.push(reminder);
      }
    }

    for (const todo of this.todos) {
      this.todoByRecord.set(todo.recordName, todo);
      this.todoByID.set(todo.id, todo);
    }
    for (const space of this.spaces) {
      this.spaceByRecord.set(space.recordName, space);
      this.spaceByID.set(space.id, space);
    }
    for (const todo of this.todos) {
      if (!todo.parentRef) continue;
      const siblings = this.childrenByRecord.get(todo.parentRef) ?? [];
      siblings.push(todo);
      this.childrenByRecord.set(todo.parentRef, siblings);
    }
    for (const list of this.childrenByRecord.values()) list.sort((a, b) => a.sortIndex - b.sortIndex);
    for (const reminder of this.reminders) {
      if (!reminder.todoRef) continue;
      const list = this.remindersByTodo.get(reminder.todoRef) ?? [];
      list.push(reminder);
      this.remindersByTodo.set(reminder.todoRef, list);
    }
    this.spaces.sort((a, b) => a.sortIndex - b.sortIndex);
  }

  todo(id: string): Todo | undefined {
    return this.todoByID.get(id.toUpperCase());
  }
  space(id: string): Space | undefined {
    return this.spaceByID.get(id.toUpperCase());
  }
  spaceOf(todo: Todo): Space | undefined {
    return todo.spaceRef ? this.spaceByRecord.get(todo.spaceRef) : undefined;
  }
  parentOf(todo: Todo): Todo | undefined {
    return todo.parentRef ? this.todoByRecord.get(todo.parentRef) : undefined;
  }
  templateOf(todo: Todo): Todo | undefined {
    return todo.recurrenceTemplateRef ? this.todoByRecord.get(todo.recurrenceTemplateRef) : undefined;
  }
  children(todo: Todo): Todo[] {
    return this.childrenByRecord.get(todo.recordName) ?? [];
  }
  remindersOf(todo: Todo): Reminder[] {
    return this.remindersByTodo.get(todo.recordName) ?? [];
  }

  /** Every to-do beneath this one. Walks with a visited set, so a cycle cannot hang it. */
  descendants(todo: Todo): Todo[] {
    const seen = new Set([todo.recordName]);
    const result: Todo[] = [];
    const queue = [...this.children(todo)];
    while (queue.length > 0) {
      const node = queue.shift()!;
      if (seen.has(node.recordName)) continue;
      seen.add(node.recordName);
      result.push(node);
      queue.push(...this.children(node));
    }
    return result;
  }

  ancestors(todo: Todo): Todo[] {
    const seen = new Set([todo.recordName]);
    const result: Todo[] = [];
    let current = this.parentOf(todo);
    while (current && !seen.has(current.recordName)) {
      seen.add(current.recordName);
      result.push(current);
      current = this.parentOf(current);
    }
    return result;
  }
}

const isResolved = (todo: Todo) => todo.state === "completed" || todo.state === "cancelled";
const isTemplate = (todo: Todo) => todo.recurrence !== undefined;

// MARK: - Tools

export class TodoTools {
  constructor(
    private readonly backend: TodoStoreBackend,
    private readonly settings: ToolSettings,
  ) {}

  private now(): number {
    return this.settings.now?.() ?? Date.now();
  }

  private get timeZone(): string {
    return this.settings.timeZone;
  }

  async call(name: string, args: Args): Promise<Json> {
    switch (name) {
      case "list_todos": return this.listTodos(args);
      case "get_todo": return this.getTodo(args);
      case "list_spaces": return this.listSpaces(args);
      case "create_todo": return this.createTodo(args);
      case "cancel_todo": return this.cancelTodo(args);
      default: throw new ToolError(`Unknown tool “${name}”.`);
    }
  }

  private async snapshot(): Promise<Snapshot> {
    const records = await this.backend.fetchRecords([RecordType.todo, RecordType.space, RecordType.reminder]);
    await this.inlineLongNotes(records);
    const ids = records
      .filter((record) => record.recordType === RecordType.todo)
      .map((record) => record.fields?.CD_uuid?.value)
      .filter((value): value is string => typeof value === "string");
    const created = new Set((await this.backend.createdByClaude(ids)).map((id) => id.toUpperCase()));
    return new Snapshot(records, created);
  }

  /**
   * Notes long enough that the mirror moved them into an asset
   * (`CD_notes_ckAsset`) are fetched back, so a long note reads like a short one.
   */
  private async inlineLongNotes(records: CKRecord[]): Promise<void> {
    for (const record of records) {
      const fields = record.fields;
      if (!fields || fields.CD_notes !== undefined) continue;
      const asset = fields.CD_notes_ckAsset?.value as { downloadURL?: string } | undefined;
      if (!asset?.downloadURL) continue;
      const text = await this.backend.fetchAsset(asset.downloadURL);
      if (text !== undefined) fields.CD_notes = { value: text, type: "STRING" };
    }
  }

  // MARK: list_todos

  private async listTodos(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, ["list", "space_id", "project_id", "query", "include_resolved", "limit", "offset"]);
    const list = reader.string("list") ?? "all";
    const spaceID = reader.uuid("space_id");
    const projectID = reader.uuid("project_id");
    const query = reader.string("query")?.trim();
    const includeResolved = reader.bool("include_resolved") ?? false;
    const limit = reader.int("limit", 1, 500) ?? 100;
    const offset = reader.int("offset", 0, Number.MAX_SAFE_INTEGER) ?? 0;

    if ([list !== "all", spaceID !== undefined, projectID !== undefined].filter(Boolean).length > 1) {
      throw new ToolError("Pass at most one of list, space_id, and project_id.");
    }
    const lists = ["all", "inbox", "today", "tomorrow", "this_week", "next_week", "anytime", "overdue", "logbook"];
    if (!lists.includes(list)) throw new ToolError(`Unknown list “${list}”. Use one of: ${lists.join(", ")}.`);

    const snapshot = await this.snapshot();
    const now = this.now();
    let todos: Todo[];

    if (spaceID) {
      const space = snapshot.space(spaceID);
      if (!space) throw new ToolError(`No space has the id ${spaceID}.`);
      todos = snapshot.todos.filter((todo) => todo.spaceRef === space.recordName);
    } else if (projectID) {
      const project = snapshot.todo(projectID);
      if (!project?.isProject) throw new ToolError(`No project has the id ${projectID}.`);
      todos = snapshot.children(project);
    } else {
      todos = this.filterList(snapshot.todos, list, now);
    }

    if (list === "logbook") {
      todos = todos.filter(isResolved).sort((a, b) => (b.resolvedAt ?? 0) - (a.resolvedAt ?? 0));
    } else {
      if (!includeResolved && list !== "overdue") todos = todos.filter((todo) => !isResolved(todo));
      if (spaceID || projectID || list === "all" || list === "inbox" || list === "anytime") {
        todos = [...todos].sort((a, b) => a.sortIndex - b.sortIndex || (a.createdAt ?? 0) - (b.createdAt ?? 0));
      } else {
        todos = [...todos].sort((a, b) => (a.scheduled ?? a.due ?? Infinity) - (b.scheduled ?? b.due ?? Infinity));
      }
    }

    if (query) {
      const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
      todos = todos.filter((todo) => {
        const haystack = `${todo.title}\n${todo.notes}`.toLowerCase();
        return terms.every((term) => haystack.includes(term));
      });
    }

    const page = todos.slice(offset, offset + limit);
    return {
      as_of: dateTimeString(now, this.timeZone),
      time_zone: this.timeZone,
      total: todos.length,
      offset,
      count: page.length,
      has_more: offset + page.length < todos.length,
      todos: page.map((todo) => this.json(todo, snapshot)),
    };
  }

  private filterList(todos: Todo[], list: string, now: number): Todo[] {
    const tz = this.timeZone;
    const today = startOfDay(now, tz);
    const tomorrow = addDays(today, 1, tz);
    const dayAfter = addDays(today, 2, tz);
    const thisWeek = startOfWeek(now, tz, this.settings.weekStartsOnMonday);
    const nextWeek = addDays(thisWeek, 7, tz);
    const weekAfter = addDays(thisWeek, 14, tz);

    const within = (ms: number | undefined, start: number, end: number) => ms !== undefined && ms >= start && ms < end;
    const plannedFor = (todo: Todo, week: number) =>
      todo.weekAnchor !== undefined && startOfAnchoredWeek(todo.weekAnchor, tz, this.settings.weekStartsOnMonday) === week;
    const overdue = (todo: Todo) =>
      !isResolved(todo) && todo.due !== undefined && todo.due < (todo.dueHasTime ? now : today);

    switch (list) {
      case "inbox":
        return todos.filter((t) => t.bucket === "inbox" && !t.spaceRef && !t.parentRef && !isTemplate(t));
      case "today":
        return todos.filter((t) => !isTemplate(t) && (within(t.scheduled, today, tomorrow) || within(t.due, today, tomorrow) || overdue(t)));
      case "tomorrow":
        return todos.filter((t) => !isTemplate(t) && (within(t.scheduled, tomorrow, dayAfter) || within(t.due, tomorrow, dayAfter)));
      case "this_week":
        return todos.filter((t) => !isTemplate(t) &&
          (within(t.scheduled, thisWeek, nextWeek) || within(t.due, thisWeek, nextWeek) || plannedFor(t, thisWeek)));
      case "next_week":
        return todos.filter((t) => !isTemplate(t) &&
          (within(t.scheduled, nextWeek, weekAfter) || within(t.due, nextWeek, weekAfter) || plannedFor(t, nextWeek)));
      case "anytime":
        return todos.filter((t) => t.bucket === "anytime" && t.scheduled === undefined && t.weekAnchor === undefined);
      case "overdue":
        return todos.filter((t) => !isTemplate(t) && overdue(t));
      default:
        return todos;
    }
  }

  // MARK: get_todo

  private async getTodo(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, ["id"]);
    const id = reader.requiredUUID("id");
    const snapshot = await this.snapshot();
    const todo = this.existing(snapshot, id);
    return {
      as_of: dateTimeString(this.now(), this.timeZone),
      todo: {
        ...(this.json(todo, snapshot) as object),
        subtasks: snapshot.children(todo).map((child) => this.json(child, snapshot)),
        ancestors: snapshot.ancestors(todo).map(reference),
      },
    };
  }

  // MARK: list_spaces

  private async listSpaces(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, ["include_resolved"]);
    const includeResolved = reader.bool("include_resolved") ?? false;
    const snapshot = await this.snapshot();
    const projects = snapshot.todos
      .filter((todo) => todo.isProject && (includeResolved || !isResolved(todo)))
      .sort((a, b) => a.sortIndex - b.sortIndex);

    const projectJSON = (project: Todo) => ({
      id: project.id,
      title: project.title,
      state: project.state,
      color: this.resolvedColor(project, snapshot) ?? null,
      open_todo_count: snapshot.children(project).filter((child) => !isResolved(child)).length,
      created_by_claude: snapshot.createdByClaude.has(project.id),
    });

    return {
      spaces: snapshot.spaces.map((space) => ({
        id: space.id,
        name: space.name,
        symbol: space.symbolName,
        color: space.colorHex,
        hidden_by_focus: space.isHiddenByFocus,
        open_todo_count: snapshot.todos.filter((t) => t.spaceRef === space.recordName && !t.isProject && !isResolved(t)).length,
        projects: projects.filter((project) => project.spaceRef === space.recordName).map(projectJSON),
      })),
      projects_without_space: projects.filter((project) => !project.spaceRef).map(projectJSON),
    };
  }

  // MARK: create_todo

  private async createTodo(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, [
      "title", "notes", "scheduled", "week", "due", "duration_minutes", "space_id", "parent_id", "is_project",
    ]);
    const title = reader.string("title")?.trim() ?? "";
    if (!title) throw new ToolError("A to-do needs a non-empty title.");
    const notes = reader.string("notes") ?? "";
    const scheduledText = reader.string("scheduled");
    const dueText = reader.string("due");
    const duration = reader.int("duration_minutes", 1, 1440);
    const isProject = reader.bool("is_project") ?? false;
    const week = reader.string("week");
    if (week !== undefined && week !== "this_week" && week !== "next_week") {
      throw new ToolError(`week must be "this_week" or "next_week", not “${week}”.`);
    }
    const spaceID = reader.uuid("space_id");
    const parentID = reader.uuid("parent_id");

    const scheduled = scheduledText === undefined ? undefined : this.parseDate(scheduledText, "scheduled");
    const due = dueText === undefined ? undefined : this.parseDate(dueText, "due");
    if (scheduled && week) {
      throw new ToolError("A to-do is scheduled for a day or for a week, not both. Pass scheduled or week.");
    }
    if (parentID && isProject) {
      throw new ToolError("A project cannot have a parent. Drop parent_id, or create a to-do instead.");
    }

    const snapshot = await this.snapshot();
    const parent = parentID ? this.existing(snapshot, parentID) : undefined;
    if (parent && isTemplate(parent)) {
      throw new ToolError(`“${parent.title}” is a repeating series and cannot take subtasks.`);
    }
    let space = spaceID ? snapshot.space(spaceID) : undefined;
    if (spaceID && !space) throw new ToolError(`No space has the id ${spaceID}.`);
    // A parent decides its child's space — the rule the app applies when a
    // to-do moves under a project. Asking for a different one is reported.
    if (parent) {
      const parentSpace = snapshot.spaceOf(parent);
      if (space && space.recordName !== parentSpace?.recordName) {
        throw new ToolError(`“${parent.title}” is not in the space ${space.name}; a subtask lives in its parent's space. Drop space_id.`);
      }
      space = parentSpace;
    }

    const now = this.now();
    const weekAnchor = week
      ? addDays(startOfWeek(now, this.timeZone, this.settings.weekStartsOnMonday), week === "next_week" ? 7 : 0, this.timeZone)
      : undefined;

    // Filed the way `Todo.refileForCurrentScheduling` files it.
    const bucket = space || parent ? "space" : scheduled || due || weekAnchor ? "anytime" : "inbox";

    // Appended to its container, as `TodoStore.nextSortIndex` does.
    const siblings = parent
      ? snapshot.children(parent)
      : space
        ? snapshot.todos.filter((todo) => todo.spaceRef === space!.recordName)
        : snapshot.todos.filter((todo) => !todo.spaceRef && !todo.parentRef);
    const sortIndex = siblings.reduce((max, todo) => Math.max(max, todo.sortIndex), -1) + 1;

    const id = crypto.randomUUID().toUpperCase();
    const record: CKRecord = {
      recordName: crypto.randomUUID().toUpperCase(),
      recordType: RecordType.todo,
      fields: encodeNewTodo(
        {
          id, title, notes, bucket,
          scheduled: scheduled?.ms,
          scheduledHasTime: scheduled?.hasTime ?? false,
          duration: duration === undefined ? undefined : duration * 60,
          due: due?.ms,
          dueHasTime: due?.hasTime ?? false,
          weekAnchor,
          isProject,
          sortIndex,
          spaceRef: space?.recordName,
          parentRef: parent?.recordName,
          now,
        },
        snapshot.fieldTypes,
      ),
    };

    // Recorded before the write, not after: if the write lands but the
    // response is lost, Claude can still find and cancel its own to-do. An
    // entry for a write that failed names a uuid nothing will ever have.
    await this.backend.recordCreation(id);
    const saved = await this.backend.createRecord(record);

    const created = decodeTodo({ ...saved, recordType: RecordType.todo, fields: saved.fields ?? record.fields })!;
    snapshot.createdByClaude.add(id);
    return { created: this.json(created, snapshot) };
  }

  // MARK: cancel_todo

  private async cancelTodo(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, ["id"]);
    const id = reader.requiredUUID("id");
    // Once more on a conflict: the to-do changed on a device between the read
    // and the write, so the rules are checked again against the new version.
    try {
      return await this.cancelOnce(id);
    } catch (error) {
      if (!(error instanceof CloudKitConflictError)) throw error;
      return this.cancelOnce(id);
    }
  }

  private async cancelOnce(id: string): Promise<Json> {
    const snapshot = await this.snapshot();
    const todo = this.existing(snapshot, id);

    if (!snapshot.createdByClaude.has(todo.id)) {
      throw new ToolError(
        `“${todo.title}” was not created by Claude, so it cannot be cancelled through this server. Ask the user to cancel it in the app.`,
      );
    }
    if (todo.state === "cancelled") return { cancelled: this.json(todo, snapshot), already_cancelled: true };
    if (todo.state === "completed") {
      throw new ToolError(`“${todo.title}” is already completed. Only the user can change a completed to-do.`);
    }
    // Resolving a series, or one of its occurrences, is what makes the app
    // schedule the next occurrence. That logic runs only on a device, so it
    // is left to the user rather than half-done from here.
    if (isTemplate(todo) || todo.recurrenceTemplateRef) {
      throw new ToolError(`“${todo.title}” repeats. Ask the user to cancel it in the app, which handles the series.`);
    }
    const open = snapshot.children(todo).filter((child) => !isResolved(child));
    if (open.length > 0) {
      const foreign = open.filter((child) => !snapshot.createdByClaude.has(child.id)).length;
      const count = (n: number) => `${n} open subtask${n === 1 ? "" : "s"}`;
      throw new ToolError(
        foreign > 0
          ? `“${todo.title}” has ${count(open.length)}, ${foreign} of them added by the user. A to-do cannot be cancelled while its subtasks are open; ask the user.`
          : `“${todo.title}” has ${count(open.length)}. Cancel them first, one at a time, then cancel it.`,
      );
    }
    if (!todo.recordChangeTag) throw new ToolError(`iCloud did not report a version for “${todo.title}”, so it cannot be updated safely.`);

    const now = this.now();
    const fields = encodeCancellation(now, snapshot.fieldTypes);
    const saved = await this.backend.updateRecord(todo.recordName, todo.recordChangeTag, fields);
    const cancelled: Todo = { ...todo, state: "cancelled", resolvedAt: now, modifiedAt: now, recordChangeTag: saved.recordChangeTag };
    return { cancelled: this.json(cancelled, snapshot) };
  }

  // MARK: Helpers

  private existing(snapshot: Snapshot, id: string): Todo {
    const todo = snapshot.todo(id);
    if (!todo) throw new ToolError(`No to-do has the id ${id}.`);
    return todo;
  }

  private parseDate(text: string, field: string) {
    try {
      return parseDateInput(text, field, this.timeZone);
    } catch (error) {
      if (error instanceof DateInputError) throw new ToolError(error.message);
      throw error;
    }
  }

  /** The color the app draws a to-do in: its own project color, its parent's, then its space's. */
  private resolvedColor(todo: Todo, snapshot: Snapshot): string | undefined {
    if (todo.isProject && todo.colorHex) return todo.colorHex;
    const parent = snapshot.parentOf(todo);
    if (parent?.colorHex) return parent.colorHex;
    return snapshot.spaceOf(todo)?.colorHex || undefined;
  }

  private formatDate(ms: number | undefined, hasTime: boolean): string | null {
    if (ms === undefined) return null;
    return hasTime ? dateTimeString(ms, this.timeZone) : dateString(ms, this.timeZone);
  }

  /** Every field the app keeps on a to-do, in Claude-readable form. */
  json(todo: Todo, snapshot: Snapshot): Json {
    const now = this.now();
    const tz = this.timeZone;
    const space = snapshot.spaceOf(todo);
    const parent = snapshot.parentOf(todo);
    const children = snapshot.children(todo);
    const overdue = !isResolved(todo) && todo.due !== undefined && todo.due < (todo.dueHasTime ? now : startOfDay(now, tz));

    let week: Json = null;
    if (todo.weekAnchor !== undefined) {
      const thisWeek = startOfWeek(now, tz, this.settings.weekStartsOnMonday);
      const anchorWeek = startOfAnchoredWeek(todo.weekAnchor, tz, this.settings.weekStartsOnMonday);
      week = {
        starts: dateString(anchorWeek, tz),
        // Null once the week has passed: it is then neither this week nor next.
        schedule: anchorWeek === thisWeek ? "this_week" : anchorWeek === addDays(thisWeek, 7, tz) ? "next_week" : null,
      };
    }

    return {
      id: todo.id,
      title: todo.title,
      notes: todo.notes,
      notes_summary: todo.notesSummary,
      state: todo.state,
      is_resolved: isResolved(todo),
      bucket: todo.bucket,
      is_project: todo.isProject,
      scheduled: this.formatDate(todo.scheduled, todo.scheduledHasTime),
      scheduled_has_time: todo.scheduledHasTime,
      duration_minutes: todo.duration === undefined ? null : todo.duration / 60,
      due: this.formatDate(todo.due, todo.dueHasTime),
      due_has_time: todo.dueHasTime,
      is_overdue: overdue,
      week,
      color: this.resolvedColor(todo, snapshot) ?? null,
      space: space ? { id: space.id, name: space.name } : null,
      parent: parent ? reference(parent) : null,
      subtask_count: children.length,
      open_subtask_count: children.filter((child) => !isResolved(child)).length,
      subtask_ids: children.map((child) => child.id),
      reminders: snapshot.remindersOf(todo)
        .sort((a, b) => (a.createdAt ?? 0) - (b.createdAt ?? 0))
        .map((reminder) => this.reminderJSON(reminder)),
      recurrence: this.recurrenceJSON(todo, snapshot),
      imported_from_reminders: todo.importedFromReminders,
      is_new: todo.isNew,
      sort_index: todo.sortIndex,
      created_at: todo.createdAt === undefined ? null : dateTimeString(todo.createdAt, tz),
      modified_at: todo.modifiedAt === undefined ? null : dateTimeString(todo.modifiedAt, tz),
      resolved_at: todo.resolvedAt === undefined ? null : dateTimeString(todo.resolvedAt, tz),
      created_by_claude: snapshot.createdByClaude.has(todo.id),
    };
  }

  private recurrenceJSON(todo: Todo, snapshot: Snapshot): Json {
    const root = todo.recurrence ? todo : snapshot.templateOf(todo);
    const rule = root?.recurrence;
    if (!root || !rule) return null;
    const names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    const minutes = rule.timeOfDayMinutes;
    return {
      is_series: todo.recurrence !== undefined,
      series_id: root.id,
      mode: rule.mode,
      frequency: rule.frequency ?? "weekly",
      interval: rule.interval ?? 1,
      weekdays: (rule.weekdays ?? "")
        .split(",")
        .map(Number)
        .filter((day) => day >= 1 && day <= 7)
        .sort((a, b) => a - b)
        .map((day) => names[day - 1]),
      day_of_month: rule.dayOfMonth ?? null,
      time_of_day: minutes === undefined ? null : `${String(Math.floor(minutes / 60)).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`,
      ends: rule.endDate === undefined ? null : dateString(rule.endDate, this.timeZone),
      status: rule.status ?? "active",
      next_occurrence: rule.nextDate === undefined ? null : dateTimeString(rule.nextDate, this.timeZone),
    };
  }

  private reminderJSON(reminder: Reminder): Json {
    if (reminder.kind === "location") {
      return {
        id: reminder.id,
        kind: "location",
        is_active: reminder.isActive,
        place_name: reminder.placeName ?? null,
        latitude: reminder.latitude ?? null,
        longitude: reminder.longitude ?? null,
        radius_meters: reminder.radius ?? 100,
        trigger: reminder.trigger === "onDeparture" ? "on_departure" : "on_arrival",
      };
    }
    return {
      id: reminder.id,
      kind: "date_time",
      is_active: reminder.isActive,
      fires_at: reminder.fireDate === undefined ? null : dateTimeString(reminder.fireDate, this.timeZone),
    };
  }
}

function reference(todo: Todo) {
  return { id: todo.id, title: todo.title, is_project: todo.isProject };
}

// MARK: - Arguments

/**
 * Typed, strict access to a tool's arguments.
 *
 * Strict on purpose: an argument the tool does not know is an error, not
 * something to skip. That is what makes the one-at-a-time rule hold — a
 * `"todos": [...]` array is reported back instead of quietly creating nothing
 * while Claude believes it created ten.
 */
class ArgumentReader {
  private readonly args: Args;

  constructor(args: Args, allowed: string[]) {
    const unknown = Object.keys(args).filter((key) => !allowed.includes(key)).sort();
    if (unknown.length > 0) {
      throw new ToolError(
        `Unknown argument${unknown.length === 1 ? "" : "s"}: ${unknown.join(", ")}. Accepted: ${[...allowed].sort().join(", ")}.`,
      );
    }
    this.args = Object.fromEntries(Object.entries(args).filter(([, value]) => value !== null && value !== undefined));
  }

  string(key: string): string | undefined {
    const value = this.args[key];
    if (value === undefined) return undefined;
    if (typeof value !== "string") throw new ToolError(`${key} must be a string.`);
    return value;
  }

  bool(key: string): boolean | undefined {
    const value = this.args[key];
    if (value === undefined) return undefined;
    if (typeof value !== "boolean") throw new ToolError(`${key} must be true or false.`);
    return value;
  }

  int(key: string, min: number, max: number): number | undefined {
    const value = this.args[key];
    if (value === undefined) return undefined;
    if (typeof value !== "number" || !Number.isInteger(value) || value < min || value > max) {
      throw new ToolError(
        max === Number.MAX_SAFE_INTEGER
          ? `${key} must be a whole number of at least ${min}.`
          : `${key} must be a whole number from ${min} to ${max}.`,
      );
    }
    return value;
  }

  uuid(key: string): string | undefined {
    const text = this.string(key);
    if (text === undefined) return undefined;
    const trimmed = text.trim();
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(trimmed)) {
      throw new ToolError(`${key} “${text}” is not an id. Ids are UUIDs, as returned by list_todos.`);
    }
    return trimmed.toUpperCase();
  }

  requiredUUID(key: string): string {
    const id = this.uuid(key);
    if (!id) throw new ToolError(`${key} is required.`);
    return id;
  }
}
