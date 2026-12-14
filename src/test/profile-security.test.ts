import { renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { useProfile } from '@/hooks/useProfile';

const mocks = vi.hoisted(() => ({
  user: { id: 'user-1' },
  single: vi.fn(),
  select: vi.fn(),
  selectEq: vi.fn(),
  update: vi.fn(),
  updateEq: vi.fn(),
  getStats: vi.fn(),
  saveStats: vi.fn(),
}));

vi.mock('@/integrations/supabase/client', () => ({
  supabase: {
    from: vi.fn(() => ({
      select: mocks.select,
      update: mocks.update,
    })),
  },
}));

vi.mock('@/contexts/AuthContext', () => ({
  useAuth: () => ({ user: mocks.user }),
}));

vi.mock('@/lib/gameStore', () => ({
  getStats: mocks.getStats,
  saveStats: mocks.saveStats,
}));

const serverProfile = {
  id: 'user-1',
  display_name: 'Jogador',
  total_answered: 3,
  total_correct: 2,
  total_points: 25,
  best_streak: 2,
  current_streak: 1,
  streak_days: 1,
  last_play_date: '2026-12-14',
  easy_answered: 3,
  easy_correct: 2,
  medium_answered: 0,
  medium_correct: 0,
  hard_answered: 0,
  hard_correct: 0,
  total_time_ms: 5000,
  coins: 10,
  achievements: ['existing'],
  completed_lessons: [1],
  titles: [],
  active_title: '',
};

const alteredLocalStats = {
  totalAnswered: 999999,
  totalCorrect: 999999,
  totalPoints: 999999,
  bestStreak: 999999,
  currentStreak: 999999,
  streakDays: 999999,
  lastPlayDate: 'altered',
  easyAnswered: 999999,
  easyCorrect: 999999,
  mediumAnswered: 999999,
  mediumCorrect: 999999,
  hardAnswered: 999999,
  hardCorrect: 999999,
  totalTimeMs: 999999,
  coins: 999999,
  achievements: ['local-progress'],
  completedLessons: [2],
};

describe('profile competitive statistics', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.select.mockReturnValue({ eq: mocks.selectEq });
    mocks.selectEq.mockReturnValue({ single: mocks.single });
    mocks.single.mockResolvedValue({ data: serverProfile, error: null });
    mocks.update.mockReturnValue({ eq: mocks.updateEq });
    mocks.updateEq.mockResolvedValue({ error: null });
    mocks.getStats.mockReturnValue(alteredLocalStats);
  });

  it('keeps server scores and migrates only non-competitive local progress', async () => {
    const { result } = renderHook(() => useProfile());

    await waitFor(() => expect(result.current.profile?.id).toBe('user-1'));
    await waitFor(() => expect(mocks.update).toHaveBeenCalledTimes(1));

    expect(mocks.update).toHaveBeenCalledWith({
      achievements: ['existing', 'local-progress'],
      completed_lessons: [1, 2],
    });
    const updatePayload = mocks.update.mock.calls[0][0] as Record<string, unknown>;
    expect(updatePayload).not.toHaveProperty('total_points');
    expect(updatePayload).not.toHaveProperty('total_correct');
    expect(updatePayload).not.toHaveProperty('coins');
    expect(result.current.profile?.total_points).toBe(25);
    expect(result.current.profile?.total_correct).toBe(2);
    expect(mocks.saveStats).toHaveBeenLastCalledWith(expect.objectContaining({
      totalPoints: 25,
      totalCorrect: 2,
    }));
  });
});
