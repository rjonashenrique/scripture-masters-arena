import { useEffect, useState, useCallback } from 'react';
import { supabase } from '@/integrations/supabase/client';
import { Input } from '@/components/ui/input';
import { Button } from '@/components/ui/button';
import { Textarea } from '@/components/ui/textarea';
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from '@/components/ui/dialog';
import { toast } from 'sonner';
import { Plus, Pencil, Archive, ArchiveRestore, DownloadCloud, Search, Sparkles, Check, Trash2 } from 'lucide-react';
import { loadQuestions } from '@/lib/questionContent';

const CATEGORIES = ['Antigo Testamento', 'Novo Testamento', 'Vida de Jesus', 'Personagens da Bíblia', 'Milagres de Jesus', 'Profetas', 'Conhecimento Geral'];

interface GeneratedQuestion {
  question: string;
  options: string[];
  correct_answer: number;
  explanation: string;
  difficulty: string;
  category: string;
  reference: string | null;
}

interface DBQuestion {
  id: number;
  question: string;
  options: string[];
  correct_answer: number;
  explanation: string;
  difficulty: string;
  category: string;
  reference: string | null;
  status?: string;
}

const emptyForm = {
  id: null as number | null,
  question: '',
  options: ['', '', '', ''],
  correct_answer: 0,
  explanation: '',
  difficulty: 'easy',
  category: 'Antigo Testamento',
  reference: '',
};

export default function QuestionsTab() {
  const [items, setItems] = useState<DBQuestion[]>([]);
  const [search, setSearch] = useState('');
  const [loading, setLoading] = useState(true);
  const [open, setOpen] = useState(false);
  const [form, setForm] = useState(emptyForm);
  const [importing, setImporting] = useState(false);

  // AI generator
  const [genOpen, setGenOpen] = useState(false);
  const [genText, setGenText] = useState('');
  const [genCount, setGenCount] = useState(5);
  const [genDifficulty, setGenDifficulty] = useState('medium');
  const [genCategory, setGenCategory] = useState('Conhecimento Geral');
  const [generating, setGenerating] = useState(false);
  const [generated, setGenerated] = useState<GeneratedQuestion[]>([]);
  const [savingGen, setSavingGen] = useState(false);

  const generate = async () => {
    if (genText.trim().length < 20) return toast.error('Forneça um texto com mais conteúdo');
    setGenerating(true);
    setGenerated([]);
    const { data, error } = await supabase.functions.invoke('generate-questions', {
      body: { text: genText, count: genCount, difficulty: genDifficulty, category: genCategory },
    });
    setGenerating(false);
    if (error) {
      let msg = error.message;
      try {
        const ctx = await (error as any).context?.json?.();
        if (ctx?.error) msg = ctx.error;
      } catch { /* ignore */ }
      return toast.error('Erro ao gerar: ' + msg);
    }
    const qs: GeneratedQuestion[] = data?.questions ?? [];
    if (qs.length === 0) return toast.error('Nenhuma pergunta gerada. Tente outro texto.');
    setGenerated(qs);
    toast.success(`${qs.length} perguntas geradas. Revise e salve.`);
  };

  const saveGenerated = async () => {
    if (generated.length === 0) return;
    setSavingGen(true);
    const { error } = await supabase.from('quiz_questions').insert(generated as any);
    setSavingGen(false);
    if (error) return toast.error('Erro ao salvar: ' + error.message);
    toast.success(`${generated.length} perguntas adicionadas ao banco`);
    setGenerated([]);
    setGenText('');
    setGenOpen(false);
    load();
  };

  const removeGenerated = (idx: number) => {
    setGenerated((prev) => prev.filter((_, i) => i !== idx));
  };

  const load = useCallback(async () => {
    setLoading(true);
    const { data } = await supabase
      .from('quiz_questions')
      .select('id, question, options, correct_answer, explanation, difficulty, category, reference, status')
      .order('id', { ascending: true })
      .limit(1000);
    setItems(((data as any[]) ?? []).map((d) => ({ ...d, options: Array.isArray(d.options) ? d.options : [] })));
    setLoading(false);
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const importFromApp = async () => {
    setImporting(true);
    let staticQuestions;
    try {
      staticQuestions = await loadQuestions();
    } catch {
      setImporting(false);
      return toast.error('Não foi possível carregar as perguntas do app');
    }
    const rows = staticQuestions.map((q) => ({
      id: q.id,
      correct_answer: q.correct,
      question: q.question,
      options: q.options as unknown as string[],
      explanation: q.explanation,
      difficulty: q.difficulty,
      category: q.category,
      reference: q.reference ?? null,
    }));
    const { error } = await supabase.from('quiz_questions').upsert(rows as any, { onConflict: 'id' });
    setImporting(false);
    if (error) return toast.error('Erro ao importar: ' + error.message);
    toast.success(`${rows.length} perguntas importadas`);
    load();
  };

  const openNew = () => {
    setForm(emptyForm);
    setOpen(true);
  };

  const openEdit = (q: DBQuestion) => {
    setForm({
      id: q.id,
      question: q.question || '',
      options: [0, 1, 2, 3].map((i) => q.options[i] ?? ''),
      correct_answer: q.correct_answer ?? 0,
      explanation: q.explanation || '',
      difficulty: q.difficulty || 'easy',
      category: q.category || 'Antigo Testamento',
      reference: q.reference || '',
    });
    setOpen(true);
  };

  const save = async () => {
    if (!form.question.trim()) return toast.error('Informe a pergunta');
    if (form.options.some((o) => !o.trim())) return toast.error('Preencha as 4 alternativas');
    const payload = {
      question: form.question.trim(),
      options: form.options,
      correct_answer: form.correct_answer,
      explanation: form.explanation.trim(),
      difficulty: form.difficulty,
      category: form.category,
      reference: form.reference.trim() || null,
    };
    let error;
    if (form.id) {
      ({ error } = await supabase.from('quiz_questions').update(payload as any).eq('id', form.id));
    } else {
      ({ error } = await supabase.from('quiz_questions').insert(payload as any));
    }
    if (error) return toast.error('Erro ao salvar');
    toast.success('Salvo');
    setOpen(false);
    load();
  };

  const setQuestionStatus = async (question: DBQuestion, status: 'archived' | 'draft') => {
    const action = status === 'archived' ? 'arquivar' : 'restaurar como rascunho';
    if (!window.confirm(`Deseja ${action} esta pergunta? O histórico de partidas será preservado.`)) return;
    const { error } = await (supabase.rpc as any)('admin_set_question_status', {
      p_id: question.id,
      p_status: status,
    });
    if (error) return toast.error('Não foi possível atualizar a pergunta: ' + error.message);
    toast.success(status === 'archived' ? 'Pergunta arquivada; histórico preservado.' : 'Pergunta restaurada como rascunho.');
    load();
  };

  const filtered = items.filter((q) =>
    (q.question || '').toLowerCase().includes(search.toLowerCase()),
  );

  return (
    <div className="space-y-3">
      <div className="flex gap-2">
        <Button onClick={openNew} size="sm" className="flex-1">
          <Plus size={14} /> Nova
        </Button>
        <Button onClick={importFromApp} size="sm" variant="outline" disabled={importing} className="flex-1">
          <DownloadCloud size={14} /> {importing ? 'Importando...' : 'Importar do app'}
        </Button>
      </div>
      <Button onClick={() => setGenOpen(true)} size="sm" variant="secondary" className="w-full">
        <Sparkles size={14} /> Gerar com IA a partir de um texto
      </Button>
      <div className="relative">
        <Search size={16} className="absolute left-3 top-1/2 -translate-y-1/2 text-muted-foreground" />
        <Input
          placeholder="Buscar pergunta..."
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          className="pl-9"
        />
      </div>
      <p className="text-[10px] text-muted-foreground">{items.length} perguntas no banco</p>

      {loading ? (
        <p className="text-sm text-muted-foreground py-8 text-center">Carregando...</p>
      ) : filtered.length === 0 ? (
        <p className="text-sm text-muted-foreground py-8 text-center">
          Nenhuma pergunta. Use "Importar do app" para começar.
        </p>
      ) : (
        filtered.map((q) => (
          <div key={q.id} className="glass-card p-3">
            <div className="flex items-start justify-between gap-2">
              <div className="min-w-0">
                <p className="text-sm font-semibold text-foreground">{q.question}</p>
                <p className="text-[10px] text-muted-foreground mt-1">
                  {q.difficulty} • {q.category} • {q.reference || 'Sem referência'}
                  <span className="ml-1 rounded bg-muted px-1.5 py-0.5">{q.status === 'archived' ? 'Arquivada' : q.status === 'draft' ? 'Rascunho' : 'Publicada'}</span>
                </p>
              </div>
              <div className="flex gap-1 shrink-0">
                <Button variant="ghost" size="icon" className="h-8 w-8" aria-label="Editar pergunta" onClick={() => openEdit(q)}>
                  <Pencil size={14} />
                </Button>
                <Button variant="ghost" size="icon" className="h-8 w-8" aria-label={q.status === 'archived' ? 'Restaurar como rascunho' : 'Arquivar pergunta'} onClick={() => setQuestionStatus(q, q.status === 'archived' ? 'draft' : 'archived')}>
                  {q.status === 'archived' ? <ArchiveRestore size={14} /> : <Archive size={14} className="text-muted-foreground" />}
                </Button>
              </div>
            </div>
          </div>
        ))
      )}

      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent className="max-h-[85vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle>{form.id ? 'Editar pergunta' : 'Nova pergunta'}</DialogTitle>
          </DialogHeader>
          <div className="space-y-3">
            <Textarea
              placeholder="Pergunta"
              value={form.question}
              onChange={(e) => setForm({ ...form, question: e.target.value })}
            />
            {form.options.map((opt, i) => (
              <div key={i} className="flex items-center gap-2">
                <input
                  type="radio"
                  name="correct"
                  checked={form.correct_answer === i}
                  onChange={() => setForm({ ...form, correct_answer: i })}
                  className="shrink-0"
                />
                <Input
                  placeholder={`Alternativa ${i + 1}`}
                  value={opt}
                  onChange={(e) => {
                    const options = [...form.options];
                    options[i] = e.target.value;
                    setForm({ ...form, options });
                  }}
                />
              </div>
            ))}
            <p className="text-[10px] text-muted-foreground">Marque a alternativa correta no botão à esquerda.</p>
            <Textarea
              placeholder="Explicação"
              value={form.explanation}
              onChange={(e) => setForm({ ...form, explanation: e.target.value })}
            />
            <div className="grid grid-cols-2 gap-2">
              <select
                value={form.difficulty}
                onChange={(e) => setForm({ ...form, difficulty: e.target.value })}
                className="h-10 rounded-md border border-input bg-background px-3 text-sm"
              >
                <option value="easy">Fácil</option>
                <option value="medium">Médio</option>
                <option value="hard">Difícil</option>
              </select>
              <select
                value={form.category}
                onChange={(e) => setForm({ ...form, category: e.target.value })}
                className="h-10 rounded-md border border-input bg-background px-3 text-sm"
              >
                {['Antigo Testamento', 'Novo Testamento', 'Vida de Jesus', 'Personagens da Bíblia', 'Milagres de Jesus', 'Profetas', 'Conhecimento Geral'].map((c) => (
                  <option key={c} value={c}>{c}</option>
                ))}
              </select>
            </div>
            <Input
              placeholder="Referência (ex: Gênesis 6:14)"
              value={form.reference}
              onChange={(e) => setForm({ ...form, reference: e.target.value })}
            />
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setOpen(false)}>Cancelar</Button>
            <Button onClick={save}>Salvar</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={genOpen} onOpenChange={(o) => { if (!generating && !savingGen) setGenOpen(o); }}>
        <DialogContent className="max-h-[88vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle className="flex items-center gap-2">
              <Sparkles size={18} className="text-secondary" /> Gerar perguntas com IA
            </DialogTitle>
          </DialogHeader>
          <div className="space-y-3">
            <Textarea
              placeholder="Cole aqui um texto, passagem bíblica ou resumo. A IA criará perguntas baseadas nele."
              value={genText}
              onChange={(e) => setGenText(e.target.value)}
              className="min-h-[140px]"
            />
            <div className="grid grid-cols-3 gap-2">
              <div>
                <label className="text-[10px] text-muted-foreground">Quantidade</label>
                <Input
                  type="number"
                  min={1}
                  max={15}
                  value={genCount}
                  onChange={(e) => setGenCount(Math.min(Math.max(parseInt(e.target.value) || 1, 1), 15))}
                />
              </div>
              <div>
                <label className="text-[10px] text-muted-foreground">Dificuldade</label>
                <select
                  value={genDifficulty}
                  onChange={(e) => setGenDifficulty(e.target.value)}
                  className="h-10 w-full rounded-md border border-input bg-background px-2 text-sm"
                >
                  <option value="easy">Fácil</option>
                  <option value="medium">Médio</option>
                  <option value="hard">Difícil</option>
                </select>
              </div>
              <div>
                <label className="text-[10px] text-muted-foreground">Categoria</label>
                <select
                  value={genCategory}
                  onChange={(e) => setGenCategory(e.target.value)}
                  className="h-10 w-full rounded-md border border-input bg-background px-2 text-sm"
                >
                  {CATEGORIES.map((c) => (
                    <option key={c} value={c}>{c}</option>
                  ))}
                </select>
              </div>
            </div>
            <Button onClick={generate} disabled={generating} className="w-full">
              <Sparkles size={14} /> {generating ? 'Gerando...' : 'Gerar perguntas'}
            </Button>

            {generated.length > 0 && (
              <div className="space-y-2 pt-2 border-t border-border">
                <p className="text-xs font-semibold text-foreground">{generated.length} perguntas geradas (revise):</p>
                {generated.map((q, idx) => (
                  <div key={idx} className="glass-card p-3 space-y-1">
                    <div className="flex items-start justify-between gap-2">
                      <p className="text-sm font-semibold text-foreground">{q.question}</p>
                      <Button variant="ghost" size="icon" className="h-7 w-7 shrink-0" onClick={() => removeGenerated(idx)}>
                        <Trash2 size={13} className="text-destructive" />
                      </Button>
                    </div>
                    <ul className="text-xs space-y-0.5">
                      {q.options.map((o, i) => (
                        <li key={i} className={i === q.correct_answer ? 'text-secondary font-medium flex items-center gap-1' : 'text-muted-foreground'}>
                          {i === q.correct_answer && <Check size={12} />} {o}
                        </li>
                      ))}
                    </ul>
                    {q.explanation && <p className="text-[10px] text-muted-foreground italic">{q.explanation}</p>}
                    {q.reference && <p className="text-[10px] text-secondary">{q.reference}</p>}
                  </div>
                ))}
              </div>
            )}
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setGenOpen(false)} disabled={generating || savingGen}>Fechar</Button>
            {generated.length > 0 && (
              <Button onClick={saveGenerated} disabled={savingGen}>
                {savingGen ? 'Salvando...' : `Salvar ${generated.length} no banco`}
              </Button>
            )}
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
