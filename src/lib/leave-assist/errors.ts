/**
 * Something the assistant needs (the employee's schedule, project dates, the balance check)
 * could not be loaded or did not look right. The assistant then says so and stops: it never
 * falls back to a guessed Monday–Friday week, an assumed balance or a project deadline.
 * The manual leave form is unaffected.
 */
export class AssistUnavailableError extends Error {
  constructor(
    /** What could not be used, in words an employee can read. */
    message: string,
    /** Which part failed (for tests and logs). */
    public readonly part: 'calendar' | 'events' | 'balance' = 'calendar',
  ) {
    super(message)
    this.name = 'AssistUnavailableError'
  }
}
