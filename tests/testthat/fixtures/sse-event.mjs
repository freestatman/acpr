export async function readFirstSseEvent(reader) {
  const decoder = new TextDecoder();
  let buffer = "";
  for (;;) {
    const { value, done } = await reader.read();
    if (done) throw new Error("The stream ended before its first SSE event");
    buffer += decoder.decode(value, { stream: true });
    const end = buffer.indexOf("\n\n");
    if (end >= 0) {
      const event = buffer.slice(0, end);
      if (!event.startsWith("data: ")) throw new Error("Expected an SSE data event");
      return JSON.parse(event.slice(6));
    }
  }
}
