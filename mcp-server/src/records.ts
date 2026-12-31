// The app's SwiftData store, as CloudKit sees it.
//
// SwiftData syncs through NSPersistentCloudKitContainer, which mirrors each
// entity into the private database's `com.apple.coredata.cloudkit.zone` as a
// record type `CD_<Entity>` with fields `CD_<attribute>`. Bools are INT64,
// dates TIMESTAMP (milliseconds), UUIDs STRING. A to-one relationship is a
// field named for the relationship holding the related record's name — the
// mirror has used a plain string for this, but a reference is read too, and
// writes copy whichever form the existing records use (see `FieldTypes`).
//
// This file is the only place that knows those names. If a model in the app
// gains or renames a stored property, update the mapping here.

export const ZONE_NAME = "com.apple.coredata.cloudkit.zone";

export const RecordType = {
  todo: "CD_Todo",
  space: "CD_Space",
  reminder: "CD_Reminder",
} as const;

/** A field as CloudKit Web Services sends and accepts it. */
export interface CKField {
  value: unknown;
  type?: string;
}

/** A record as CloudKit Web Services sends it. */
export interface CKRecord {
  recordName: string;
  recordType?: string;
  recordChangeTag?: string;
  fields?: Record<string, CKField>;
  deleted?: boolean;
  serverErrorCode?: string;
  reason?: string;
}

export interface Todo {
  recordName: string;
  /** The version CloudKit last saw; an update must name it or is refused as a conflict. */
  recordChangeTag?: string;
  id: string;
  title: string;
  notes: string;
  /** The mirror moved the notes out of the record, into `CD_notes_ckAsset`. */
  notesInAsset: boolean;
  notesSummary: string;
  state: string;
  bucket: string;
  scheduled?: number;
  scheduledHasTime: boolean;
  /** Seconds. */
  duration?: number;
  due?: number;
  dueHasTime: boolean;
  weekAnchor?: number;
  isProject: boolean;
  colorHex?: string;
  importedFromReminders: boolean;
  sortIndex: number;
  isNew: boolean;
  createdAt?: number;
  modifiedAt?: number;
  resolvedAt?: number;
  spaceRef?: string;
  parentRef?: string;
  recurrenceTemplateRef?: string;
  recurrence?: {
    mode: string;
    frequency?: string;
    interval?: number;
    weekdays?: string;
    dayOfMonth?: number;
    timeOfDayMinutes?: number;
    endDate?: number;
    status?: string;
    nextDate?: number;
  };
}

export interface Space {
  recordName: string;
  id: string;
  name: string;
  symbolName: string;
  colorHex: string;
  sortIndex: number;
  isHiddenByFocus: boolean;
}

export interface Reminder {
  recordName: string;
  id: string;
  kind: string;
  fireDate?: number;
  latitude?: number;
  longitude?: number;
  radius?: number;
  placeName?: string;
  trigger: string;
  isActive: boolean;
  createdAt?: number;
  todoRef?: string;
}

/**
 * The CloudKit type each field was last seen with, by record type.
 *
 * Gathered from the records the mirror wrote, so that a record this server
 * creates is spelled exactly as one the app created — in particular whether a
 * relationship is a string or a reference.
 */
export type FieldTypes = Record<string, Record<string, string>>;

// MARK: - Reading

function raw(record: CKRecord, name: string): unknown {
  return record.fields?.[`CD_${name}`]?.value;
}

function str(record: CKRecord, name: string): string | undefined {
  const value = raw(record, name);
  return typeof value === "string" ? value : undefined;
}

function num(record: CKRecord, name: string): number | undefined {
  const value = raw(record, name);
  if (typeof value === "number") return value;
  if (typeof value === "string" && value.trim() !== "" && !Number.isNaN(Number(value))) return Number(value);
  return undefined;
}

function bool(record: CKRecord, name: string): boolean {
  const value = raw(record, name);
  return value === 1 || value === true || value === "1";
}

/** A relationship's target, as a record name, whether stored as a string or a reference. */
function ref(record: CKRecord, name: string): string | undefined {
  const value = raw(record, name);
  if (typeof value === "string" && value !== "") return value;
  if (value && typeof value === "object" && "recordName" in value) {
    const recordName = (value as { recordName?: unknown }).recordName;
    return typeof recordName === "string" ? recordName : undefined;
  }
  return undefined;
}

export function decodeTodo(record: CKRecord): Todo | undefined {
  const id = str(record, "uuid");
  if (!id) return undefined;
  const mode = str(record, "recurrenceModeRaw");
  return {
    recordName: record.recordName,
    recordChangeTag: record.recordChangeTag,
    id: id.toUpperCase(),
    title: str(record, "title") ?? "",
    notes: str(record, "notes") ?? "",
    notesInAsset: Boolean(raw(record, "notes_ckAsset")),
    notesSummary: str(record, "notesSummary") ?? "",
    state: str(record, "stateRaw") ?? "open",
    bucket: str(record, "bucketRaw") ?? "inbox",
    scheduled: num(record, "assignedDate"),
    scheduledHasTime: bool(record, "assignedHasTime"),
    duration: num(record, "duration"),
    due: num(record, "dueDate"),
    dueHasTime: bool(record, "dueHasTime"),
    weekAnchor: num(record, "weekAnchor"),
    isProject: bool(record, "isProject"),
    colorHex: str(record, "colorHex"),
    importedFromReminders: bool(record, "importedFromReminders"),
    sortIndex: num(record, "sortIndex") ?? 0,
    isNew: bool(record, "isNew"),
    createdAt: num(record, "createdAt"),
    modifiedAt: num(record, "modifiedAt"),
    resolvedAt: num(record, "resolvedAt"),
    spaceRef: ref(record, "space"),
    parentRef: ref(record, "parent"),
    recurrenceTemplateRef: ref(record, "recurrenceTemplate"),
    recurrence: mode
      ? {
          mode,
          frequency: str(record, "recurrenceFrequencyRaw"),
          interval: num(record, "recurrenceInterval"),
          weekdays: str(record, "recurrenceWeekdaysRaw"),
          dayOfMonth: num(record, "recurrenceDayOfMonth"),
          timeOfDayMinutes: num(record, "recurrenceTimeOfDayMinutes"),
          endDate: num(record, "recurrenceEndDate"),
          status: str(record, "recurrenceStatusRaw"),
          nextDate: num(record, "recurrenceNextDate"),
        }
      : undefined,
  };
}

export function decodeSpace(record: CKRecord): Space | undefined {
  const id = str(record, "uuid");
  if (!id) return undefined;
  return {
    recordName: record.recordName,
    id: id.toUpperCase(),
    name: str(record, "name") ?? "",
    symbolName: str(record, "symbolName") ?? "square.stack",
    colorHex: str(record, "colorHex") ?? "",
    sortIndex: num(record, "sortIndex") ?? 0,
    isHiddenByFocus: bool(record, "isHiddenByFocus"),
  };
}

export function decodeReminder(record: CKRecord): Reminder | undefined {
  const id = str(record, "uuid");
  if (!id) return undefined;
  return {
    recordName: record.recordName,
    id: id.toUpperCase(),
    kind: str(record, "kindRaw") ?? "dateTime",
    fireDate: num(record, "fireDate"),
    latitude: num(record, "latitude"),
    longitude: num(record, "longitude"),
    radius: num(record, "radius"),
    placeName: str(record, "placeName"),
    trigger: str(record, "triggerRaw") ?? "onArrival",
    isActive: raw(record, "isActive") === undefined ? true : bool(record, "isActive"),
    createdAt: num(record, "createdAt"),
    todoRef: ref(record, "todo"),
  };
}

// MARK: - Writing

/** What a new to-do needs, already validated and filed. */
export interface NewTodo {
  id: string;
  title: string;
  notes: string;
  bucket: string;
  scheduled?: number;
  scheduledHasTime: boolean;
  duration?: number;
  due?: number;
  dueHasTime: boolean;
  weekAnchor?: number;
  isProject: boolean;
  sortIndex: number;
  spaceRef?: string;
  parentRef?: string;
  now: number;
}

/**
 * The fields of a new `CD_Todo` record.
 *
 * Every non-optional attribute of the app's `Todo` is written explicitly,
 * defaults included, rather than trusting the mirror to fill in a missing
 * field: an absent field imports as nil, and a nil in a non-optional column
 * fails the whole import batch on the device.
 *
 * Optional attributes with no value are left out — that is how the mirror
 * itself spells nil.
 */
export function encodeNewTodo(todo: NewTodo, types: FieldTypes): Record<string, CKField> {
  const known = types[RecordType.todo] ?? {};
  const fields: Record<string, CKField> = {};

  const put = (name: string, value: unknown, defaultType: string) => {
    if (value === undefined) return;
    const key = `CD_${name}`;
    const type = known[key] ?? defaultType;
    fields[key] = { value, type };
  };
  const putRef = (name: string, recordName: string | undefined) => {
    if (!recordName) return;
    const key = `CD_${name}`;
    if (known[key] === "REFERENCE") {
      fields[key] = { value: { recordName, action: "NONE" }, type: "REFERENCE" };
    } else {
      fields[key] = { value: recordName, type: "STRING" };
    }
  };

  put("entityName", "Todo", "STRING");
  put("uuid", todo.id, "STRING");
  put("title", todo.title, "STRING");
  put("notes", todo.notes, "STRING");
  put("notesSummary", "", "STRING");
  put("stateRaw", "open", "STRING");
  put("bucketRaw", todo.bucket, "STRING");
  put("assignedDate", todo.scheduled, "TIMESTAMP");
  put("assignedHasTime", todo.scheduledHasTime ? 1 : 0, "INT64");
  put("duration", todo.duration, "DOUBLE");
  put("dueDate", todo.due, "TIMESTAMP");
  put("dueHasTime", todo.dueHasTime ? 1 : 0, "INT64");
  put("weekAnchor", todo.weekAnchor, "TIMESTAMP");
  put("isProject", todo.isProject ? 1 : 0, "INT64");
  put("importedFromReminders", 0, "INT64");
  put("sortIndex", todo.sortIndex, "INT64");
  // Claude is an automated source, like the Reminders importer: what it adds
  // should carry the "new" dot until the user has seen it.
  put("isNew", 1, "INT64");
  put("createdAt", todo.now, "TIMESTAMP");
  put("modifiedAt", todo.now, "TIMESTAMP");
  putRef("space", todo.spaceRef);
  putRef("parent", todo.parentRef);
  return fields;
}

/** How each field a write can change is stored: its attribute, its usual type, and its value there. */
const updatable: [keyof Todo, string, string, (value: any) => unknown][] = (() => {
  const same = (value: unknown) => value;
  const flag = (value: unknown) => (value ? 1 : 0);
  return [
    ["title", "title", "STRING", same],
    ["notes", "notes", "STRING", same],
    ["notesSummary", "notesSummary", "STRING", same],
    ["state", "stateRaw", "STRING", same],
    ["bucket", "bucketRaw", "STRING", same],
    ["scheduled", "assignedDate", "TIMESTAMP", same],
    ["scheduledHasTime", "assignedHasTime", "INT64", flag],
    ["duration", "duration", "DOUBLE", same],
    ["due", "dueDate", "TIMESTAMP", same],
    ["dueHasTime", "dueHasTime", "INT64", flag],
    ["weekAnchor", "weekAnchor", "TIMESTAMP", same],
    ["isProject", "isProject", "INT64", flag],
    ["sortIndex", "sortIndex", "INT64", same],
    ["isNew", "isNew", "INT64", flag],
    ["resolvedAt", "resolvedAt", "TIMESTAMP", same],
    ["spaceRef", "space", "STRING", same],
    ["parentRef", "parent", "STRING", same],
  ];
})();

/**
 * The fields that turn `before` into `after`: only what differs, plus the
 * modification time. Sent as an update, so every other field is left as it is.
 *
 * A value that is gone is sent as null, which clears the field — how the
 * mirror spells nil.
 */
export function encodeUpdate(before: Todo, after: Todo, types: FieldTypes): Record<string, CKField> {
  const known = types[RecordType.todo] ?? {};
  const fields: Record<string, CKField> = {};
  for (const [property, name, defaultType, encode] of updatable) {
    if (before[property] === after[property]) continue;
    const key = `CD_${name}`;
    const type = known[key] ?? defaultType;
    const value = after[property] === undefined ? null : encode(after[property]);
    fields[key] = { value: type === "REFERENCE" && value !== null ? { recordName: value, action: "NONE" } : value, type };
  }
  // Notes the mirror had moved into an asset now live in the record again;
  // left behind, the asset would still hold the old text.
  if (fields.CD_notes && before.notesInAsset) {
    fields.CD_notes_ckAsset = { value: null, type: known.CD_notes_ckAsset ?? "ASSETID" };
  }
  fields.CD_modifiedAt = { value: after.modifiedAt, type: known.CD_modifiedAt ?? "TIMESTAMP" };
  return fields;
}

// MARK: - Telling the server's writes from the app's

/**
 * A digest of everything about a to-do that a person can change.
 *
 * The server keeps the digest of what it last wrote. A to-do with any other
 * digest has been changed by something else — the app.
 *
 * It covers what the to-do says, not that it was written to. A change the
 * person has undone is no change, so the modification time, which the app's
 * undo moves, is left out. So is what the app writes without the person
 * changing the to-do: `isNew`, `notesSummary`, and `sortIndex`, which is
 * renumbered on every row when any row in the list is dragged.
 *
 * `spaceID` and `parentID` are the app's ids for them, not record names:
 * undoing a delete brings a to-do back as a new record, and its subtasks then
 * point at a new name for the same parent.
 *
 * A property added to the app's `Todo` that a person can edit belongs here.
 */
export async function fingerprint(todo: Todo, spaceID: string | undefined, parentID: string | undefined): Promise<string> {
  // To the second, so a date that comes back from a device a rounding error
  // away still matches. The server writes whole seconds only.
  const seconds = (ms: number | undefined) => (ms === undefined ? null : Math.round(ms / 1000));
  const content = [
    todo.title, todo.notes, todo.state, todo.bucket,
    seconds(todo.scheduled), todo.scheduledHasTime, todo.duration ?? null,
    seconds(todo.due), todo.dueHasTime, seconds(todo.weekAnchor),
    todo.isProject, todo.colorHex ?? null, spaceID ?? null, parentID ?? null,
    todo.recurrence !== undefined, todo.recurrenceTemplateRef !== undefined,
    seconds(todo.resolvedAt),
  ];
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(content)));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** Record every field's type, by record type, from records the mirror wrote. */
export function collectFieldTypes(records: CKRecord[], into: FieldTypes = {}): FieldTypes {
  for (const record of records) {
    if (!record.recordType || !record.fields) continue;
    const forType = (into[record.recordType] ??= {});
    for (const [key, field] of Object.entries(record.fields)) {
      if (field.type && !forType[key]) forType[key] = field.type;
    }
  }
  return into;
}
