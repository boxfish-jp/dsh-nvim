export const redact_text = (text: string): string =>
  text.replace(/(^|[^A-Za-z0-9_])(token=)(?:[^\s&#"'(),:;\]}[<>?]*)/gimu, (whole: string, head: string, keyword: string): string => `${head}${keyword}[redacted]`);

export const format_error = (value: unknown): string => {
  const lines: string[] = [];
  collect_error(value, [], lines);
  return lines.join('\n');
};

const emit_line = (lines: string[], text: string): void => {
  for (const line of text.split('\n')) {
    if (line.trim() === '') continue;
    lines.push(redact_text(line));
  }
};

const collect_error = (value: unknown, seen: readonly object[], lines: string[]): void => {
  if (value === undefined || value === null) return;
  if (typeof value === 'string') {
    emit_line(lines, value);
    return;
  }
  if (typeof value !== 'object') {
    emit_line(lines, safe_string(value));
    return;
  }
  if (seen.includes(value)) {
    lines.push('[cyclic]');
    return;
  }
  const next = [...seen, value];
  const fields = value as Record<string, unknown>;
  let emitted = false;
  const name = read_text_field(fields, 'name');
  if (name !== undefined && name.trim() !== '') {
    emit_line(lines, name);
    emitted = true;
  }
  const message = read_text_field(fields, 'message');
  if (message !== undefined && message.trim() !== '') {
    emit_line(lines, message);
    emitted = true;
  }
  const stack = read_text_field(fields, 'stack');
  if (stack !== undefined && stack.trim() !== '') {
    emit_line(lines, stack);
    emitted = true;
  }
  const cause = read_field(fields, 'cause');
  if (cause !== undefined && cause !== null && cause !== '') {
    collect_error(cause, next, lines);
    emitted = true;
  }
  const errors = read_field(fields, 'errors');
  if (errors !== undefined && errors !== null && errors !== '') {
    if (Array.isArray(errors)) {
      for (const item of errors) collect_error(item, next, lines);
    } else {
      collect_error(errors, next, lines);
    }
    emitted = true;
  }
  if (!emitted) emit_line(lines, safe_string(value));
};

const read_field = (fields: Record<string, unknown>, key: string): unknown => {
  try {
    return fields[key];
  } catch {
    return undefined;
  }
};

const read_text_field = (fields: Record<string, unknown>, key: string): string | undefined => {
  const value = read_field(fields, key);
  return typeof value === 'string' ? value : undefined;
};

const safe_string = (value: unknown): string => {
  try {
    return String(value);
  } catch {
    return '[unprintable]';
  }
};
