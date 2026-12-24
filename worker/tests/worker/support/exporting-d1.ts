export const exportRunning = "D1_ERROR: Currently processing a long-running export.";

class StatementOfThisDatabase {
  constructor(
    private readonly database: ExportingD1,
    readonly sql: string
  ) {}

  bind(): StatementOfThisDatabase {
    return new StatementOfThisDatabase(this.database, this.sql);
  }

  async all(): Promise<{ results: unknown[] }> {
    this.database.ask([this.sql]);
    return { results: [] };
  }

  async first(): Promise<null> {
    this.database.ask([this.sql]);
    return null;
  }

  async run(): Promise<object> {
    this.database.ask([this.sql]);
    return {};
  }
}

export class ExportingD1 {
  refusalsLeft = 0;
  brokenWith: string | undefined;
  asked = 0;
  refused = 0;
  readonly answered: string[][] = [];

  ask(statements: string[]): void {
    this.asked += 1;
    if (this.brokenWith !== undefined) throw new Error(this.brokenWith);
    if (this.refusalsLeft > 0) {
      this.refusalsLeft -= 1;
      this.refused += 1;
      throw new Error(exportRunning);
    }
    this.answered.push(statements);
  }

  prepare(sql: string): StatementOfThisDatabase {
    return new StatementOfThisDatabase(this, sql);
  }

  async batch(statements: unknown[]): Promise<object[]> {
    const own = statements.map((statement) => {
      if (!(statement instanceof StatementOfThisDatabase)) throw new TypeError("D1 batch takes only statements this database prepared");
      return statement.sql;
    });
    this.ask(own);
    return own.map(() => ({}));
  }
}
