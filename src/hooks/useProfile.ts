import { useEffect, useState, useCallback, useRef } from 'react';
import { supabase } from '@/integrations/supabase/client';
import { useAuth } from '@/contexts/AuthContext';
import { PlayerStats, getStats, saveStats } from '@/lib/gameStore';

export interface Profile {
  id: string;
  display_name: string;
  total_answered: number;
  total_correct: number;
  total_points: number;
  best_streak: number;
  current_streak: number;
  streak_days: number;
  last_play_date: string;
  easy_answered: number;
  easy_correct: number;
  medium_answered: number;
  medium_correct: number;
  hard_answered: number;
  hard_correct: number;
  total_time_ms: number;
  coins: number;
  achievements: string[];
  completed_lessons: number[];
  titles?: string[];
  active_title?: string;
}

function profileToStats(profile: Profile): PlayerStats {
  return {
    totalAnswered: profile.total_answered,
    totalCorrect: profile.total_correct,
    totalPoints: profile.total_points,
    bestStreak: profile.best_streak,
    currentStreak: profile.current_streak,
    streakDays: profile.streak_days,
    lastPlayDate: profile.last_play_date,
    easyAnswered: profile.easy_answered,
    easyCorrect: profile.easy_correct,
    mediumAnswered: profile.medium_answered,
    mediumCorrect: profile.medium_correct,
    hardAnswered: profile.hard_answered,
    hardCorrect: profile.hard_correct,
    totalTimeMs: profile.total_time_ms,
    coins: profile.coins,
    achievements: profile.achievements,
    completedLessons: profile.completed_lessons,
  };
}

export function useProfile() {
  const { user } = useAuth();
  const [profile, setProfile] = useState<Profile | null>(null);
  const [loading, setLoading] = useState(true);
  const localProgress = useRef<PlayerStats | null>(null);

  const fetchProfile = useCallback(async () => {
    if (!user) {
      setProfile(null);
      setLoading(false);
      return;
    }

    localProgress.current = getStats();
    const { data, error } = await supabase
      .from('profiles')
      .select('*')
      .eq('id', user.id)
      .single();

    if (!error && data) {
      const p: Profile = {
        ...data,
        achievements: Array.isArray(data.achievements)
          ? data.achievements.filter((item): item is string => typeof item === 'string')
          : [],
        completed_lessons: Array.isArray(data.completed_lessons)
          ? data.completed_lessons.filter((item): item is number => typeof item === 'number')
          : [],
        titles: Array.isArray(data.titles)
          ? data.titles.filter((item): item is string => typeof item === 'string')
          : [],
        active_title: data.active_title || '',
      };
      setProfile(p);
      saveStats(profileToStats(p));
    }
    setLoading(false);
  }, [user]);

  useEffect(() => {
    fetchProfile();
  }, [fetchProfile]);

  // Apenas progresso não competitivo pode ser importado do dispositivo.
  // Pontos, respostas, sequências e demais estatísticas vêm de partidas validadas.
  useEffect(() => {
    if (!user || !profile || !localProgress.current) return;

    const local = localProgress.current;
    localProgress.current = null;
    const achievements = [...new Set([...profile.achievements, ...local.achievements])];
    const completedLessons = [...new Set([...profile.completed_lessons, ...local.completedLessons])];
    const changed = achievements.length !== profile.achievements.length
      || completedLessons.length !== profile.completed_lessons.length;

    if (!changed) return;
    const merged = { ...profile, achievements, completed_lessons: completedLessons };
    setProfile(merged);
    saveStats(profileToStats(merged));
    void supabase
      .from('profiles')
      .update({ achievements, completed_lessons: completedLessons })
      .eq('id', user.id);
  }, [profile, user]);

  return { profile, loading, fetchProfile };
}
