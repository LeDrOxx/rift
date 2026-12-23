import { describe, expect, it } from 'vitest';
import { turnEnd } from '../src/sessions.js';

const DIAG = '[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=tool_use';
const failed = { subtype: 'error_during_execution', is_error: true, errors: [DIAG] };

describe('turnEnd', () => {
  it('marks a turn the user stopped, without the diagnostic', () => {
    expect(turnEnd(failed, 'user', 200)).toEqual({ stopped: true, error: 'you stopped this reply.' });
  });
  it('explains a stop at the plan limit', () => {
    expect(turnEnd(failed, 'limit', 200)).toEqual({ error: 'your Claude plan limit was reached.' });
  });
  it('never shows a diagnostic line, but keeps real errors', () => {
    expect(turnEnd(failed, undefined, 200).error).not.toContain('ede_diagnostic');
    expect(turnEnd({ ...failed, errors: [DIAG, 'API Error: 529 overloaded'] }, undefined, 200)).toEqual({ error: 'API Error: 529 overloaded' });
  });
  it('explains guardrails and leaves a finished turn alone', () => {
    expect(turnEnd({ subtype: 'error_max_turns', is_error: true }, undefined, 200).error).toContain('200 turns');
    expect(turnEnd({ subtype: 'success' }, 'user', 200)).toEqual({});
  });
});
