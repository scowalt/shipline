export type Received = {
  method: string;
  path: string;
  query: string;
  authorization: string | null;
  body: string;
};

export type Sink = {
  url: string;
  received: Received[];
  answerWith: (status: number) => void;
  waitFor: (count: number) => Promise<Received[]>;
  stop: () => void;
};

export function startSink(): Sink {
  const received: Received[] = [];
  let status = 200;
  const server = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    async fetch(request) {
      const url = new URL(request.url);
      received.push({
        method: request.method,
        path: url.pathname,
        query: url.search,
        authorization: request.headers.get("authorization"),
        body: await request.text(),
      });
      return new Response("{}", { status });
    },
  });
  return {
    url: `http://127.0.0.1:${server.port}`,
    received,
    answerWith: (next) => {
      status = next;
    },
    waitFor: async (count) => {
      const deadline = Date.now() + 10_000;
      while (received.length < count && Date.now() < deadline) await Bun.sleep(50);
      return received.slice();
    },
    stop: () => server.stop(true),
  };
}

export type ReportedException = {
  apiKey: string;
  event: string;
  distinctId: string;
  library: string;
  handler: string;
  transaction: string;
  requestUrl: string | undefined;
  mechanism: { type: string; handled: boolean };
  value: string;
};

export function reportedException(received: Received): ReportedException {
  const event = JSON.parse(received.body);
  const thrown = event.properties.$exception_list[0];
  return {
    apiKey: event.api_key,
    event: event.event,
    distinctId: event.distinct_id,
    library: event.properties.$lib,
    handler: event.properties.handler,
    transaction: event.properties.transaction,
    requestUrl: event.properties.request_url,
    mechanism: thrown.mechanism,
    value: thrown.value,
  };
}
