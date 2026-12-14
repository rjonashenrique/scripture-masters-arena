export interface JourneyQuestion {
  id: string;
  question: string;
  options: [string, string, string, string];
  answer: number;
  explanation: string;
  reference: string;
}

export interface JourneyChapter {
  id: number;
  title: string;
  subtitle: string;
  icon: string;
  lessonTitle: string;
  questions: JourneyQuestion[];
}
