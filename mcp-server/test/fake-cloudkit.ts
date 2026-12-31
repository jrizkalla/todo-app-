import { CloudKitConflictError, type TodoStoreBackend } from "../src/cloudkit";
import { type CKField, type CKRecord, RecordType } from "../src/records";

/** An in-memory stand-in for the CloudKit zone, with records shaped like the mirror's. */
export class FakeCloudKit implements TodoStoreBackend {
  records = new Map<string, CKRecord>();
  created = new Set<string>();
  written = new Map<string, string[]>();
  deletes: string[] = [];
  writes: CKRecord[] = [];
  updates: { recordName: string; fields: Record<string, CKField> }[] = [];
  /** Runs once, just before the next update or delete lands: a device editing the record mid-call. */
  beforeNextUpdate?: () => void;
  private counter = 0;
  private tag = 0;

  /** Relationship fields as the mirror wrote them; flip to test the reference form. */
  constructor(private readonly relationshipType: "STRING" | "REFERENCE" = "STRING") {}

  private rel(recordName: string): CKField {
    return this.relationshipType === "REFERENCE"
      ? { value: { recordName, action: "NONE" }, type: "REFERENCE" }
      : { value: recordName, type: "STRING" };
  }

  addSpace(name: string): { recordName: string; id: string } {
    const recordName = `space-${++this.counter}`;
    const id = crypto.randomUUID().toUpperCase();
    this.records.set(recordName, {
      recordName,
      recordType: RecordType.space,
      fields: {
        CD_entityName: { value: "Space", type: "STRING" },
        CD_uuid: { value: id, type: "STRING" },
        CD_name: { value: name, type: "STRING" },
        CD_symbolName: { value: "house", type: "STRING" },
        CD_colorHex: { value: "#336699", type: "STRING" },
        CD_sortIndex: { value: this.counter, type: "INT64" },
        CD_isHiddenByFocus: { value: 0, type: "INT64" },
      },
    });
    return { recordName, id };
  }

  addTodo(options: {
    title: string;
    notes?: string;
    state?: string;
    isProject?: boolean;
    space?: string;
    parent?: string;
    due?: number;
    dueHasTime?: boolean;
    scheduled?: number;
    bucket?: string;
    sortIndex?: number;
    resolvedAt?: number;
  }): { recordName: string; id: string } {
    const recordName = `todo-${++this.counter}`;
    const id = crypto.randomUUID().toUpperCase();
    const fields: Record<string, CKField> = {
      CD_entityName: { value: "Todo", type: "STRING" },
      CD_uuid: { value: id, type: "STRING" },
      CD_title: { value: options.title, type: "STRING" },
      CD_notes: { value: options.notes ?? "", type: "STRING" },
      CD_notesSummary: { value: "", type: "STRING" },
      CD_stateRaw: { value: options.state ?? "open", type: "STRING" },
      CD_bucketRaw: { value: options.bucket ?? (options.space || options.parent ? "space" : "inbox"), type: "STRING" },
      CD_assignedHasTime: { value: 0, type: "INT64" },
      CD_dueHasTime: { value: options.dueHasTime ? 1 : 0, type: "INT64" },
      CD_isProject: { value: options.isProject ? 1 : 0, type: "INT64" },
      CD_importedFromReminders: { value: 0, type: "INT64" },
      CD_sortIndex: { value: options.sortIndex ?? 0, type: "INT64" },
      CD_isNew: { value: 0, type: "INT64" },
      CD_createdAt: { value: 1_700_000_000_000 + this.counter, type: "TIMESTAMP" },
      CD_modifiedAt: { value: 1_700_000_000_000 + this.counter, type: "TIMESTAMP" },
    };
    if (options.due !== undefined) fields.CD_dueDate = { value: options.due, type: "TIMESTAMP" };
    if (options.scheduled !== undefined) fields.CD_assignedDate = { value: options.scheduled, type: "TIMESTAMP" };
    if (options.resolvedAt !== undefined) fields.CD_resolvedAt = { value: options.resolvedAt, type: "TIMESTAMP" };
    if (options.space) fields.CD_space = this.rel(options.space);
    if (options.parent) fields.CD_parent = this.rel(options.parent);
    this.records.set(recordName, { recordName, recordType: RecordType.todo, recordChangeTag: `t${++this.tag}`, fields });
    return { recordName, id };
  }

  addReminder(todoRecordName: string): void {
    const recordName = `reminder-${++this.counter}`;
    this.records.set(recordName, {
      recordName,
      recordType: RecordType.reminder,
      fields: {
        CD_uuid: { value: crypto.randomUUID(), type: "STRING" },
        CD_kindRaw: { value: "dateTime", type: "STRING" },
        CD_fireDate: { value: 1_800_000_000_000, type: "TIMESTAMP" },
        CD_isActive: { value: 1, type: "INT64" },
        CD_todo: this.rel(todoRecordName),
      },
    });
  }

  /** Change a record the way a device would, bumping its version. */
  edit(recordName: string, fields: Record<string, CKField>): void {
    const record = this.records.get(recordName)!;
    record.fields = { ...record.fields, ...fields };
    // A null clears the field, which then no longer comes back at all.
    for (const [key, field] of Object.entries(fields)) if (field.value === null) delete record.fields[key];
    record.recordChangeTag = `t${++this.tag}`;
  }

  todoCount(): number {
    return [...this.records.values()].filter((r) => r.recordType === RecordType.todo).length;
  }

  // TodoStoreBackend

  async fetchRecords(recordTypes: string[]) {
    // Deep copies, as a network read would return.
    return [...this.records.values()]
      .filter((record) => recordTypes.includes(record.recordType ?? ""))
      .map((record) => structuredClone(record));
  }
  async createRecord(record: CKRecord) {
    this.writes.push(structuredClone(record));
    const saved = { ...structuredClone(record), recordChangeTag: `t${++this.tag}` };
    this.records.set(record.recordName, saved);
    return saved;
  }
  async updateRecord(recordName: string, recordChangeTag: string, fields: Record<string, CKField>) {
    const hook = this.beforeNextUpdate;
    this.beforeNextUpdate = undefined;
    hook?.();
    const record = this.records.get(recordName);
    if (!record) throw new Error(`no record ${recordName}`);
    if (record.recordChangeTag !== recordChangeTag) throw new CloudKitConflictError("conflict");
    this.updates.push({ recordName, fields: structuredClone(fields) });
    this.edit(recordName, fields);
    return structuredClone(record);
  }
  async deleteRecord(recordName: string, recordChangeTag: string) {
    const hook = this.beforeNextUpdate;
    this.beforeNextUpdate = undefined;
    hook?.();
    const record = this.records.get(recordName);
    if (!record) throw new Error(`no record ${recordName}`);
    if (record.recordChangeTag !== recordChangeTag) throw new CloudKitConflictError("conflict");
    this.deletes.push(recordName);
    this.records.delete(recordName);
  }
  async recordCreation(todoID: string, fingerprint: string) {
    this.created.add(todoID.toUpperCase());
    this.written.set(todoID.toUpperCase(), [fingerprint]);
  }
  async recordWrite(todoID: string, fingerprint: string) {
    this.written.set(todoID.toUpperCase(), [...(this.written.get(todoID.toUpperCase()) ?? []), fingerprint]);
  }
  async settleWrite(todoID: string, fingerprint: string) {
    this.written.set(todoID.toUpperCase(), [fingerprint]);
  }
  async adoptTodos(fingerprints: Record<string, string>) {
    for (const [id, print] of Object.entries(fingerprints)) if (!this.written.has(id)) this.written.set(id, [print]);
  }
  async forgetTodo(todoID: string) {
    this.created.delete(todoID.toUpperCase());
    this.written.delete(todoID.toUpperCase());
  }
  async writtenByClaude(todoIDs: string[]) {
    return Object.fromEntries(todoIDs.filter((id) => this.written.has(id)).map((id) => [id, this.written.get(id)!]));
  }
  async createdByClaude(todoIDs: string[]) {
    return todoIDs.filter((id) => this.created.has(id.toUpperCase()));
  }
  async fetchAsset() {
    return "long notes from an asset";
  }
}
