import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../stores/stone_log.dart';
import '../kit.dart';

String _two(int n) => n.toString().padLeft(2, '0');

/// `dd/MM/yyyy HH:MM:SS` — a Stone localiza a transação pela data e hora.
String _when(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_two(d.day)}/${_two(d.month)}/${d.year} ${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';
}

/// Histórico das cobranças e estornos feitos na maquininha: data, valor,
/// resultado e ATK de cada um. Daqui o operador estorna um cartão ou tira a
/// 2ª via do comprovante.
class StoneLogScreen extends StatefulWidget {
  const StoneLogScreen({super.key});

  @override
  State<StoneLogScreen> createState() => _StoneLogScreenState();
}

class _StoneLogScreenState extends State<StoneLogScreen> {
  String? _busyId;

  @override
  void initState() {
    super.initState();
    app.stoneLog.addListener(_changed);
  }

  @override
  void dispose() {
    app.stoneLog.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refund(StoneOp e) async {
    final ok = await confirm(
      context,
      title: 'Estornar ${brl(e.amountCents / 100)}?',
      message:
          'O valor volta para o cliente pela maquininha. O pagamento NÃO é apagado da venda no Mobizweb: '
          'ajuste a venda pelo PDV web depois do estorno.',
      confirmLabel: 'Estornar',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busyId = e.id);
    // Se a cobrança ainda está nos pendentes, o estorno também a tira de lá.
    final pending = app.ledger.pending.where((p) => p.atk == e.atk).firstOrNull;
    String? error;
    if (pending != null) {
      error = await app.ledger.refund(pending);
    } else {
      final r = await app.terminal.refund(atk: e.atk!, amountCents: e.amountCents);
      error = r.success ? null : r.failureMessage;
    }
    if (!mounted) return;
    setState(() => _busyId = null);
    toast(context, error ?? 'Estorno concluído.', error: error != null);
  }

  Future<void> _reprint(StoneOp e) async {
    setState(() => _busyId = e.id);
    final error = await app.terminal.reprint(e.atk!);
    if (!mounted) return;
    setState(() => _busyId = null);
    toast(context, error ?? '2ª via enviada.', error: error != null);
  }

  Future<void> _clear() async {
    final ok = await confirm(
      context,
      title: 'Limpar o histórico?',
      message: 'Apaga só esta lista do aparelho. As transações continuam no app da Stone.',
      confirmLabel: 'Limpar',
      danger: true,
    );
    if (ok) await app.stoneLog.clear();
  }

  @override
  Widget build(BuildContext context) {
    final entries = app.stoneLog.entries;
    return Scaffold(
      backgroundColor: C.bg,
      body: Column(
        children: [
          AppHeader(
            title: 'Operações da maquininha',
            subtitle: 'Cobranças e estornos deste aparelho',
            onBack: () => Navigator.pop(context),
          ),
          Expanded(
            child: entries.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Note('Nenhuma cobrança feita na maquininha por este aparelho ainda.'),
                    ),
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
                    children: [
                      for (final e in entries) _tile(e),
                      const SizedBox(height: 4),
                      Btn('Limpar histórico', kind: BtnKind.dangerSoft, dense: true, onTap: _clear),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _tile(StoneOp e) {
    final busy = _busyId == e.id;
    final title = e.isPayment
        ? '${e.typeLabel}${(e.installments ?? 0) >= 2 ? ' ${e.installments}x' : ''}'
        : 'Estorno · ${e.typeLabel}';
    final status = e.isPayment
        ? (e.ok ? (e.canceledAt != null ? 'APROVADA · ESTORNADA' : 'APROVADA') : 'NÃO APROVADA')
        : (e.ok ? 'ESTORNO APROVADO' : 'ESTORNO NÃO CONCLUÍDO');
    final good = e.ok && e.canceledAt == null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: C.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: e.ok ? C.line : C.red200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: T.sm(w: T.bold))),
              Text(brl(e.amountCents / 100), style: T.sm(w: T.bold, c: C.primary700)),
            ],
          ),
          const SizedBox(height: 2),
          Text(status, style: T.xs(w: T.bold, c: good ? C.emerald600 : C.red700)),
          Text(_when(e.at), style: T.xs(c: C.zinc600)),
          if (!e.ok) Text('${e.message ?? 'Sem mensagem'} (código ${e.code})', style: T.xs(c: C.red700)),
          if (e.atk != null) SelectableText('ATK ${e.atk}', style: T.xs(w: T.medium, c: C.zinc700)),
          if (e.authorizationCode != null || e.card != null)
            Text(
              [if (e.authorizationCode != null) 'Autorização ${e.authorizationCode}', ?e.card].join(' · '),
              style: T.xs(c: C.zinc500),
            ),
          if (e.canceledAt != null) Text('Estornada em ${_when(e.canceledAt!)}', style: T.xs(c: C.zinc500)),
          if (e.isPayment && e.ok && e.atk != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (e.canRefund)
                  SizedBox(
                    width: 110,
                    child: Btn(
                      'Estornar',
                      kind: BtnKind.secondary,
                      dense: true,
                      loading: busy,
                      onTap: busy ? null : () => _refund(e),
                    ),
                  ),
                SizedBox(
                  width: 110,
                  child: Btn('2ª via', kind: BtnKind.secondary, dense: true, onTap: busy ? null : () => _reprint(e)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
