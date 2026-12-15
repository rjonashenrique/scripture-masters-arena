import { beforeEach, describe, expect, it, vi } from 'vitest';

const { invoke } = vi.hoisted(() => ({ invoke: vi.fn() }));

vi.mock('@/integrations/supabase/client', () => ({
  supabase: { functions: { invoke } },
}));

describe('protected quiz content', () => {
  beforeEach(() => {
    vi.resetModules();
    invoke.mockReset();
  });

  it('does not fall back to public answers when the protected request fails', async () => {
    invoke.mockResolvedValue({ data: null, error: new Error('Unauthorized') });
    const { loadQuestions } = await import('@/lib/questionContent');

    await expect(loadQuestions()).rejects.toThrow('Unauthorized');
    expect(invoke).toHaveBeenCalledWith('quiz-content');
  });
});
