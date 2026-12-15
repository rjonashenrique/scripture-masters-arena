export type Difficulty = 'easy' | 'medium' | 'hard';
export type Category =
  | 'Antigo Testamento'
  | 'Novo Testamento'
  | 'Vida de Jesus'
  | 'Personagens da Bíblia'
  | 'Milagres de Jesus'
  | 'Profetas'
  | 'Conhecimento Geral';

export interface Question {
  id: number;
  question: string;
  options: [string, string, string, string];
  correct: number;
  explanation: string;
  difficulty: Difficulty;
  category: Category;
  reference?: string;
}
