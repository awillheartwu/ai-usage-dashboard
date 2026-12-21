import fs from "node:fs";

const DEFAULT_CHUNK_BYTES = 4 * 1024 * 1024;

export class IncrementalJsonlStore {
  constructor(filePath, normalizeLine, { chunkBytes = DEFAULT_CHUNK_BYTES } = {}) {
    this.filePath = filePath;
    this.normalizeLine = normalizeLine;
    this.chunkBytes = chunkBytes;
    this.entries = [];
    this.nextOffset = 0;
    this.pending = Buffer.alloc(0);
    this.inode = null;
    this.dev = null;
    this.size = 0;
    this.mtimeMs = null;
    this.lines = 0;
    this.badLines = 0;
    this.exists = false;
    this.initialized = false;
  }

  reset() {
    this.entries = [];
    this.nextOffset = 0;
    this.pending = Buffer.alloc(0);
    this.inode = null;
    this.dev = null;
    this.size = 0;
    this.mtimeMs = null;
    this.lines = 0;
    this.badLines = 0;
  }

  #consume(lineBuffer) {
    const line = lineBuffer.toString("utf8").trim();
    if (!line) return;
    this.lines += 1;
    let parsed;
    try {
      parsed = JSON.parse(line);
    } catch {
      this.badLines += 1;
      return;
    }
    try {
      const entry = this.normalizeLine(parsed);
      if (entry) this.entries.push(entry);
      else this.badLines += 1;
    } catch {
      this.badLines += 1;
    }
  }

  refresh() {
    let stat;
    try {
      stat = fs.statSync(this.filePath);
    } catch {
      const changed = this.exists || this.initialized;
      this.reset();
      this.exists = false;
      this.initialized = true;
      return changed;
    }

    if (!stat.isFile()) {
      const changed = this.exists || this.initialized;
      this.reset();
      this.exists = false;
      this.initialized = true;
      return changed;
    }

    const identityChanged =
      !this.initialized ||
      (this.inode !== null && (this.inode !== stat.ino || this.dev !== stat.dev)) ||
      stat.size < this.nextOffset;

    if (identityChanged) {
      this.reset();
      this.inode = stat.ino;
      this.dev = stat.dev;
    }
    this.exists = true;

    const unchanged =
      this.initialized &&
      !identityChanged &&
      stat.size === this.nextOffset &&
      stat.mtimeMs === this.mtimeMs;

    if (unchanged) return false;

    let position = this.nextOffset;
    const fd = fs.openSync(this.filePath, "r");
    try {
      while (position < stat.size) {
        const length = Math.min(this.chunkBytes, stat.size - position);
        const buffer = Buffer.allocUnsafe(length);
        const bytesRead = fs.readSync(fd, buffer, 0, length, position);
        if (bytesRead <= 0) break;
        position += bytesRead;

        const incoming = buffer.subarray(0, bytesRead);
        const combined = this.pending.length
          ? Buffer.concat([this.pending, incoming])
          : incoming;

        let start = 0;
        let newlineIndex;
        while ((newlineIndex = combined.indexOf(10, start)) !== -1) {
          this.#consume(combined.subarray(start, newlineIndex));
          start = newlineIndex + 1;
        }
        this.pending =
          start < combined.length
            ? Buffer.from(combined.subarray(start))
            : Buffer.alloc(0);
      }
    } finally {
      fs.closeSync(fd);
    }

    this.nextOffset = position;
    this.size = stat.size;
    this.mtimeMs = stat.mtimeMs;
    this.initialized = true;
    return true;
  }
}
