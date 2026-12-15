import { supabase } from '@/integrations/supabase/client';
import type { Question } from '@/data/questions';

let cachedQuestions: Question[] | null = null;
let pendingRequest: Promise<Question[]> | null = null;

function isQuestion(value: unknown): value is Question {
  if (!value || typeof value !== 'object') return false;
  const question = value as Partial<Question>;
  return Number.isInteger(question.id)
    && typeof question.question === 'string'
    && Array.isArray(question.options)
    && question.options.length === 4
    && question.options.every((option) => typeof option === 'string')
    && Number.isInteger(question.correct)
    && Number(question.correct) >= 0
    && Number(question.correct) <= 3
    && typeof question.explanation === 'string'
    && ['easy', 'medium', 'hard'].includes(question.difficulty ?? '')
    && typeof question.category === 'string';
}

export function loadQuestions(): Promise<Question[]> {
  if (cachedQuestions) return Promise.resolve(cachedQuestions);
  if (pendingRequest) return pendingRequest;

  pendingRequest = supabase.functions.invoke('quiz-content').then(({ data, error }) => {
    if (error) throw error;
    const questions = (data as { questions?: unknown } | null)?.questions;
    if (!Array.isArray(questions) || questions.length === 0 || !questions.every(isQuestion)) {
      throw new Error('Conteúdo do quiz indisponível');
    }
    cachedQuestions = questions;
    return questions;
  }).finally(() => {
    pendingRequest = null;
  });

  return pendingRequest;
}
