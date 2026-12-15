import { useEffect, useState } from 'react';
import type { Question } from '@/data/questions';
import { loadQuestions } from '@/lib/questionContent';

export function useQuizQuestions() {
  const [questions, setQuestions] = useState<Question[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(false);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setError(false);
    void loadQuestions().then((result) => {
      if (cancelled) return;
      setQuestions(result);
      setLoading(false);
    }).catch(() => {
      if (cancelled) return;
      setQuestions([]);
      setError(true);
      setLoading(false);
    });
    return () => { cancelled = true; };
  }, [attempt]);

  return {
    questions,
    loading,
    error,
    retry: () => setAttempt((value) => value + 1),
  };
}
