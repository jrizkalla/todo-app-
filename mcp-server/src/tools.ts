import { CloudKitConflictError, type TodoStoreBackend } from "./cloudkit";
import {
  DateInputError, addDays, dateString, dateTimeString, parseDateInput, startOfAnchoredWeek, startOfDay, startOfWeek,
} from "./dates";
import {
  type CKRecord, type FieldTypes, type Reminder, type Space, type Todo,
  RecordType, collectFieldTypes, decodeReminder, decodeSpace, decodeTodo, encodeNewTodo, encodeUpdate,
  fingerprint,
} from "./records";

// The tools Claude gets, and the rules they enforce.
//
// These rules shape the surface, enforced here rather than left to the tool
// descriptions — a description is a request, this is the permission:
//
// * Reading is unrestricted: every to-do, with every field the app keeps.
// * Creating is one at a time. `create_todo` takes a single to-do and has no
//   array parameter, no subtask list, and rejects unknown arguments, so a
//   `"todos": [...]` smuggled in is an error rather than silently dropped.
//   The protocol layer refuses JSON-RPC batches for the same reason.
// * A to-do that only Claude has touched is Claude's to change. `update_todo`
//   and `delete_todo` work on a to-do this server created for as long as it
//   reads the way Claude left it. Once the app has edited it, it is the
//   user's, unless they undo the edit. See `fingerprint` for how the two are
//   told apart; whenever that cannot be settled, the to-do counts as edited.
// * Cancelling reaches a little further: `cancel_todo` also works on a to-do
//   Claude created and the user has since edited, because it loses nothing. A
//   cancelled to-do stays in the Logbook, where the user can reopen it.
// * A call changes one record. Nothing cascades, so a to-do with open subtasks
//   cannot be resolved (the app's rule), and one with any subtasks cannot be
//   deleted: the app would take them with it, the user's included.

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

/** A property of `update_todo` that null clears. */
const clearable = (type: string, description: string, more: Record<string, unknown> = {}) =>
  ({ type: [type, "null"], description: `${description} Null clears it.`, ...more });

export const toolDefinitions = [
  {
    name: "list_todos",
    title: "List to-dos",
    description:
      "List to-dos with all of their metadata: state, schedule, due date, week plan, duration, space, " +
      "project or parent, subtasks, reminders, recurrence, color, timestamps, whether Claude created it, and " +
      "whether Claude may edit it. " +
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
    name: "update_todo",
    title: "Edit a to-do only Claude has touched",
    description:
      "Change one to-do that Claude created and the user has not edited in the app (editable_by_claude is true): " +
      "its text, dates, place, or state, including completing or reopening it. Pass only what should change; " +
      "everything else stays as it is. Once the user edits a to-do in the app it is theirs, unless they undo " +
      "the edit, and this refuses. " +
      "A to-do with open subtasks cannot be completed or cancelled until they are resolved. Subtasks keep their " +
      "own space when their parent moves; to bring one along, update it with the same parent_id.",
    inputSchema: {
      type: "object",
      properties: {
        id: idProperty,
        title: { type: "string", description: "The new title. Markdown is allowed." },
        notes: clearable("string", "The new notes, replacing the old ones entirely. Markdown is allowed."),
        state: { type: "string", enum: ["open", "started", "completed", "cancelled"], description: "The new state." },
        scheduled: clearable("string", `When to do it. ${dateDescription} Replaces a week plan.`),
        week: {
          type: ["string", "null"],
          enum: ["this_week", "next_week", null],
          description: "Plan it for a week rather than a day, replacing scheduled. Null clears it.",
        },
        due: clearable("string", `The deadline. ${dateDescription}`),
        duration_minutes: clearable("integer", "How long the work takes, for the calendar.", { minimum: 1, maximum: 1440 }),
        space_id: clearable("string", "Move it to this space, out of any project or parent it was in."),
        parent_id: clearable("string", "Move it inside this project or under this to-do, and into the parent's space."),
        is_project: { type: "boolean", description: "Make it a project, which takes it out of any parent, or back into a to-do." },
      },
      required: ["id"],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
  },
  {
    name: "delete_todo",
    title: "Delete a to-do only Claude has touched",
    description:
      "Permanently delete one to-do that Claude created and the user has not edited in the app " +
      "(editable_by_claude is true). It cannot be undone, and the to-do does not go to the Logbook; to keep a " +
      "record of it, use cancel_todo instead. A to-do with subtasks, open or not, cannot be deleted until they " +
      "are deleted or moved out, one at a time.",
    inputSchema: { type: "object", properties: { id: idProperty }, required: ["id"], additionalProperties: false },
    annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
  },
  {
    name: "cancel_todo",
    title: "Cancel a to-do Claude created",
    description:
      "Mark a to-do that Claude created through this server as cancelled, even if the user has edited it since. " +
      "It is not deleted: it moves to the Logbook, where the user can reopen it. To-dos the user made cannot be " +
      "cancelled, so check created_by_claude first. A to-do with open subtasks cannot be cancelled until they " +
      "are resolved; cancel Claude's own subtasks first, one at a time.",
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
  /** Record names of the to-dos that read as this server last wrote them. */
  readonly untouched = new Set<string>();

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

  /** Whether Claude may edit or delete this to-do: it made it, and the app has not changed it. */
  isEditable(todo: Todo): boolean {
    return this.createdByClaude.has(todo.id) && this.untouched.has(todo.recordName);
  }

  /** The to-do's `fingerprint`. A reference to something that is gone is not the same as none. */
  fingerprint(todo: Todo): Promise<string> {
    return fingerprint(todo, this.spaceOf(todo)?.id ?? todo.spaceRef, this.parentOf(todo)?.id ?? todo.parentRef);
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

/**
 * Whether a to-do Claude created before the server kept fingerprints shows no
 * sign of an edit: still open, and not modified since it was created.
 *
 * Weaker than a fingerprint, since a few edits in the app leave the
 * modification time alone, so it only decides whether to start keeping one.
 */
const isUntrackedButUnedited = (todo: Todo) =>
  !isResolved(todo) && todo.createdAt !== undefined && todo.modifiedAt !== undefined &&
  Math.abs(todo.modifiedAt - todo.createdAt) < 1000;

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
      case "update_todo": return this.updateTodo(args);
      case "delete_todo": return this.deleteTodo(args);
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
    const snapshot = new Snapshot(records, created);
    const written = await this.backend.writtenByClaude([...created]);
    const adopted: Record<string, string> = {};
    for (const todo of snapshot.todos) {
      // This server never adds a reminder, so one is the user's doing even
      // though it leaves the to-do's own record alone.
      if (!created.has(todo.id) || snapshot.remindersOf(todo).length > 0) continue;
      const versions = written[todo.id];
      if (!versions && !isUntrackedButUnedited(todo)) continue;
      const current = await snapshot.fingerprint(todo);
      if (!versions) adopted[todo.id] = current;
      else if (!versions.includes(current)) continue;
      snapshot.untouched.add(todo.recordName);
    }
    if (Object.keys(adopted).length > 0) await this.backend.adoptTodos(adopted);
    return snapshot;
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
      editable_by_claude: snapshot.isEditable(project),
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
    const week = reader.week("week");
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
    const { space, parent } = this.destination(snapshot, spaceID, parentID);
    const now = this.stamp();
    const weekAnchor = week ? this.weekAnchor(week, now) : undefined;
    const bucket = bucketFor({ spaceRef: space?.recordName, parentRef: parent?.recordName, scheduled: scheduled?.ms, due: due?.ms, weekAnchor });
    const sortIndex = nextSortIndex(snapshot, space?.recordName, parent?.recordName);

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
    // response is lost, Claude can still find and change its own to-do. An
    // entry for a write that failed names a uuid nothing will ever have.
    await this.backend.recordCreation(id, await snapshot.fingerprint(decodeTodo(record)!));
    const saved = await this.backend.createRecord(record);

    const created = decodeTodo({ ...saved, recordType: RecordType.todo, fields: saved.fields ?? record.fields })!;
    snapshot.createdByClaude.add(id);
    snapshot.untouched.add(created.recordName);
    return { created: this.json(created, snapshot) };
  }

  // MARK: update_todo

  private async updateTodo(args: Args): Promise<Json> {
    const reader = new ArgumentReader(args, [
      "id", "title", "notes", "state", "scheduled", "week", "due", "duration_minutes", "space_id", "parent_id", "is_project",
    ]);
    const id = reader.requiredUUID("id");
    const edit = this.readEdit(reader);
    return this.retryingConflict(async () => {
      const snapshot = await this.snapshot();
      const todo = this.existing(snapshot, id);
      this.requireEditable(todo, snapshot, "edited");
      const updated = await this.write(todo, this.applying(edit, todo, snapshot), snapshot);
      return { updated: this.json(updated, snapshot) };
    });
  }

  /** The changes a call asks for, checked as far as they can be without the store. */
  private readEdit(reader: ArgumentReader) {
    const changes = ["title", "notes", "state", "scheduled", "week", "due", "duration_minutes", "space_id", "parent_id", "is_project"];
    if (!changes.some((key) => reader.has(key))) throw new ToolError(`Pass at least one thing to change: ${changes.join(", ")}.`);
    for (const key of ["title", "state", "is_project"]) {
      if (reader.clears(key)) throw new ToolError(`${key} cannot be cleared.`);
    }

    const title = reader.string("title")?.trim();
    if (title === "") throw new ToolError("A to-do needs a non-empty title.");
    const state = reader.string("state");
    const states = ["open", "started", "completed", "cancelled"];
    if (state !== undefined && !states.includes(state)) throw new ToolError(`Unknown state “${state}”. Use one of: ${states.join(", ")}.`);

    const date = (key: string) => {
      const text = reader.string(key);
      return text === undefined ? undefined : this.parseDate(text, key);
    };
    const scheduled = date("scheduled");
    const week = reader.week("week");
    if (scheduled && week) {
      throw new ToolError("A to-do is scheduled for a day or for a week, not both. Pass scheduled or week.");
    }
    const minutes = reader.int("duration_minutes", 1, 1440);
    const isProject = reader.bool("is_project");
    const parentID = reader.uuid("parent_id");
    if (parentID && isProject) throw new ToolError("A project cannot have a parent. Drop parent_id or is_project.");

    return {
      title, state, scheduled, week, isProject, parentID,
      notes: reader.clears("notes") ? "" : reader.string("notes"),
      due: date("due"),
      duration: minutes === undefined ? undefined : minutes * 60,
      spaceID: reader.uuid("space_id"),
      clears: (key: string) => reader.clears(key),
    };
  }

  /** `todo` with an edit made the way the app makes it, filing included. Changes nothing itself. */
  private applying(edit: ReturnType<TodoTools["readEdit"]>, todo: Todo, snapshot: Snapshot): Todo {
    const now = this.stamp();
    const after: Todo = { ...todo };

    if (edit.title !== undefined) after.title = edit.title;
    if (edit.notes !== undefined && edit.notes !== todo.notes) {
      after.notes = edit.notes;
      // It summarized the old notes. The app writes a new one.
      after.notesSummary = "";
    }

    if (edit.scheduled || edit.week || edit.clears("scheduled")) {
      after.scheduled = edit.scheduled?.ms;
      after.scheduledHasTime = edit.scheduled?.hasTime ?? false;
    }
    if (edit.week) after.weekAnchor = this.weekAnchor(edit.week, now);
    else if (edit.scheduled || edit.clears("week")) after.weekAnchor = undefined;
    if (edit.due || edit.clears("due")) {
      after.due = edit.due?.ms;
      after.dueHasTime = edit.due?.hasTime ?? false;
    }
    if (edit.duration !== undefined || edit.clears("duration_minutes")) after.duration = edit.duration;

    if (edit.isProject !== undefined) after.isProject = edit.isProject;
    this.place(after, edit, todo, snapshot);
    after.bucket = bucketFor(after);
    if (after.spaceRef !== todo.spaceRef || after.parentRef !== todo.parentRef) {
      after.sortIndex = nextSortIndex(snapshot, after.spaceRef, after.parentRef);
    }
    // Somewhere the user has not seen it: the app's own rule for the "new"
    // dot, which goes by the day and not the time.
    const day = (ms: number | undefined) => (ms === undefined ? undefined : startOfDay(ms, this.timeZone));
    if (
      after.spaceRef !== todo.spaceRef || after.parentRef !== todo.parentRef || after.bucket !== todo.bucket ||
      after.weekAnchor !== todo.weekAnchor || day(after.scheduled) !== day(todo.scheduled) || day(after.due) !== day(todo.due)
    ) {
      after.isNew = true;
    }

    if (edit.state !== undefined && edit.state !== todo.state) {
      after.state = edit.state;
      if (isResolved(after)) this.requireSubtasksResolved(todo, snapshot, edit.state);
      after.resolvedAt = isResolved(after) ? now : undefined;
    }
    return after;
  }

  /** Move `after` where the edit says, by the app's rules for spaces, projects and parents. */
  private place(after: Todo, edit: ReturnType<TodoTools["readEdit"]>, todo: Todo, snapshot: Snapshot): void {
    const { space, parent } = this.destination(snapshot, edit.spaceID, edit.parentID);
    if (parent) {
      if (after.isProject) throw new ToolError(`“${todo.title}” is a project, and a project cannot have a parent.`);
      if (parent.recordName === todo.recordName || snapshot.descendants(todo).includes(parent)) {
        throw new ToolError(`“${todo.title}” cannot go inside itself or one of its own subtasks.`);
      }
      after.parentRef = parent.recordName;
      after.spaceRef = space?.recordName;
      return;
    }
    // A project is never nested, and moving into a space leaves the parent.
    if (after.isProject || space || edit.clears("parent_id")) after.parentRef = undefined;
    if (space) after.spaceRef = space.recordName;
    else if (edit.clears("space_id")) {
      if (after.parentRef) throw new ToolError(`“${todo.title}” lives in its parent's space. Pass parent_id null as well to take it out of both.`);
      after.spaceRef = undefined;
    }
  }

  // MARK: delete_todo

  private async deleteTodo(args: Args): Promise<Json> {
    const id = new ArgumentReader(args, ["id"]).requiredUUID("id");
    return this.retryingConflict(async () => {
      const snapshot = await this.snapshot();
      const todo = this.existing(snapshot, id);
      this.requireEditable(todo, snapshot, "deleted");
      const subtasks = snapshot.children(todo);
      if (subtasks.length > 0) {
        const kept = subtasks.filter((child) => !snapshot.isEditable(child)).length;
        throw new ToolError(
          `“${todo.title}” has ${count(subtasks.length, "subtask")}, and deleting it would take them with it. ` +
            (kept > 0
              ? `${kept} of them ${kept === 1 ? "is" : "are"} the user's, so ask the user.`
              : "Delete them or move them out first, one at a time, then delete it."),
        );
      }
      await this.backend.deleteRecord(todo.recordName, this.version(todo));
      await this.backend.forgetTodo(todo.id);
      return { deleted: reference(todo) };
    });
  }

  // MARK: cancel_todo

  private async cancelTodo(args: Args): Promise<Json> {
    const id = new ArgumentReader(args, ["id"]).requiredUUID("id");
    return this.retryingConflict(() => this.cancelOnce(id));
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
    if (todo.state === "completed" && !snapshot.isEditable(todo)) {
      throw new ToolError(`“${todo.title}” is already completed. Only the user can change a completed to-do.`);
    }
    // Resolving a series, or one of its occurrences, is what makes the app
    // schedule the next occurrence. That logic runs only on a device, so it
    // is left to the user rather than half-done from here.
    if (isTemplate(todo) || todo.recurrenceTemplateRef) {
      throw new ToolError(`“${todo.title}” repeats. Ask the user to cancel it in the app, which handles the series.`);
    }
    this.requireSubtasksResolved(todo, snapshot, "cancelled");
    const cancelled = await this.write(todo, { ...todo, state: "cancelled", resolvedAt: this.stamp() }, snapshot);
    return { cancelled: this.json(cancelled, snapshot) };
  }

  // MARK: Changing a record

  /**
   * Run `change`, and once more on a conflict: the to-do changed on a device
   * between the read and the write, so it is read again and every rule is
   * checked against the new version.
   */
  private async retryingConflict(change: () => Promise<Json>): Promise<Json> {
    try {
      return await change();
    } catch (error) {
      if (!(error instanceof CloudKitConflictError)) throw error;
      return change();
    }
  }

  /** Write `after` over `before`, sending only what differs, and return it as saved. */
  private async write(before: Todo, after: Todo, snapshot: Snapshot): Promise<Todo> {
    const version = this.version(before);
    const stamped: Todo = { ...after, modifiedAt: this.stamp() };
    // Only while the to-do is still Claude's alone. Noting a write to one the
    // user has edited would pass their edit off as Claude's. Before the write,
    // as in `createTodo`, so a lost response does not lock Claude out.
    const written = snapshot.isEditable(before) ? await snapshot.fingerprint(stamped) : undefined;
    if (written) await this.backend.recordWrite(before.id, written);
    const saved = await this.backend.updateRecord(before.recordName, version, encodeUpdate(before, stamped, snapshot.fieldTypes));
    if (written) await this.backend.settleWrite(before.id, written);
    return { ...stamped, recordChangeTag: saved.recordChangeTag };
  }

  private version(todo: Todo): string {
    if (!todo.recordChangeTag) throw new ToolError(`iCloud did not report a version for “${todo.title}”, so it cannot be changed safely.`);
    return todo.recordChangeTag;
  }

  private requireEditable(todo: Todo, snapshot: Snapshot, verb: "edited" | "deleted"): void {
    if (snapshot.isEditable(todo)) return;
    if (!snapshot.createdByClaude.has(todo.id)) {
      throw new ToolError(
        `“${todo.title}” was not created by Claude, so it cannot be ${verb} through this server. Ask the user to change it in the app.`,
      );
    }
    throw new ToolError(
      `“${todo.title}” cannot be ${verb} through this server: the app has changed it since Claude last did, or Claude created it ` +
        "before the server kept track of that. Ask the user to change it in the app, or use cancel_todo if it should be cancelled.",
    );
  }

  /** The app's rule: a to-do cannot be resolved while its subtasks are open. */
  private requireSubtasksResolved(todo: Todo, snapshot: Snapshot, state: string): void {
    const open = snapshot.children(todo).filter((child) => !isResolved(child));
    if (open.length === 0) return;
    const foreign = open.filter((child) => !snapshot.createdByClaude.has(child.id)).length;
    throw new ToolError(
      foreign > 0
        ? `“${todo.title}” has ${count(open.length, "open subtask")}, ${foreign} of them added by the user. A to-do cannot be ${state} while its subtasks are open; ask the user.`
        : `“${todo.title}” has ${count(open.length, "open subtask")}. ${state === "cancelled" ? "Cancel" : "Resolve"} them first, one at a time.`,
    );
  }

  // MARK: Helpers

  /**
   * The time to write, in whole seconds, so that it reads back as the same
   * second after a trip through a device (see `fingerprint`).
   */
  private stamp(): number {
    return Math.floor(this.now() / 1000) * 1000;
  }

  private weekAnchor(week: Week, now: number): number {
    const thisWeek = startOfWeek(now, this.timeZone, this.settings.weekStartsOnMonday);
    return addDays(thisWeek, week === "next_week" ? 7 : 0, this.timeZone);
  }

  /** The space and parent a call names. A parent decides the space, and must be able to take subtasks. */
  private destination(snapshot: Snapshot, spaceID: string | undefined, parentID: string | undefined): { space?: Space; parent?: Todo } {
    const space = spaceID ? snapshot.space(spaceID) : undefined;
    if (spaceID && !space) throw new ToolError(`No space has the id ${spaceID}.`);
    if (!parentID) return { space };

    const parent = this.existing(snapshot, parentID);
    if (isTemplate(parent)) throw new ToolError(`“${parent.title}” is a repeating series and cannot take subtasks.`);
    // The rule the app applies when a to-do moves under a project. Asking for
    // a different space is reported.
    const parentSpace = snapshot.spaceOf(parent);
    if (space && space.recordName !== parentSpace?.recordName) {
      throw new ToolError(`“${parent.title}” is not in the space ${space.name}; a subtask lives in its parent's space. Drop space_id.`);
    }
    return { space: parentSpace, parent };
  }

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
      editable_by_claude: snapshot.isEditable(todo),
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

type Week = "this_week" | "next_week";

const count = (n: number, noun: string) => `${n} ${noun}${n === 1 ? "" : "s"}`;

/** Filed the way `Todo.refileForCurrentScheduling` files it. */
function bucketFor(todo: Pick<Todo, "spaceRef" | "parentRef" | "scheduled" | "due" | "weekAnchor">): string {
  if (todo.spaceRef || todo.parentRef) return "space";
  return todo.scheduled !== undefined || todo.due !== undefined || todo.weekAnchor !== undefined ? "anytime" : "inbox";
}

/** The position after everything already in a container, as `TodoStore.nextSortIndex` gives. */
function nextSortIndex(snapshot: Snapshot, spaceRef: string | undefined, parentRef: string | undefined): number {
  const siblings = snapshot.todos.filter((todo) =>
    parentRef ? todo.parentRef === parentRef : spaceRef ? todo.spaceRef === spaceRef : !todo.spaceRef && !todo.parentRef,
  );
  return siblings.reduce((max, todo) => Math.max(max, todo.sortIndex), -1) + 1;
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
  private readonly nulls: Set<string>;

  constructor(args: Args, allowed: string[]) {
    const unknown = Object.keys(args).filter((key) => !allowed.includes(key)).sort();
    if (unknown.length > 0) {
      throw new ToolError(
        `Unknown argument${unknown.length === 1 ? "" : "s"}: ${unknown.join(", ")}. Accepted: ${[...allowed].sort().join(", ")}.`,
      );
    }
    this.args = Object.fromEntries(Object.entries(args).filter(([, value]) => value !== null && value !== undefined));
    this.nulls = new Set(Object.keys(args).filter((key) => args[key] === null));
  }

  /** Whether the argument was passed as null, which clears a value in an edit and means nothing elsewhere. */
  clears(key: string): boolean {
    return this.nulls.has(key);
  }

  has(key: string): boolean {
    return key in this.args || this.nulls.has(key);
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

  week(key: string): Week | undefined {
    const value = this.string(key);
    if (value === undefined || value === "this_week" || value === "next_week") return value;
    throw new ToolError(`${key} must be "this_week" or "next_week", not “${value}”.`);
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
