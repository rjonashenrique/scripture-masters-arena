import type { Question } from '@/data/questions';

export function generateBattleCode(): string {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let code = '';
  for (let i = 0; i < 6; i++) {
    code += chars[Math.floor(Math.random() * chars.length)];
  }
  return code;
}

export function selectBattleQuestions(questions: Question[], count = 10): number[] {
  const shuffled = [...questions].sort(() => Math.random() - 0.5);
  return shuffled.slice(0, count).map((question) => question.id);
}

export function getQuestionById(questions: Question[], id: number): Question | undefined {
  return questions.find((question) => question.id === id);
}
