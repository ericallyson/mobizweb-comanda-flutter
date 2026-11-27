import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/storage.dart';
import '../core/uuid.dart';
import '../models/json.dart';

/// Uma operação feita nos apps da Stone (cobrança ou estorno), com o que a
/// maquininha respondeu. É o que o operador consulta para estornar um cartão
/// e o que a homologação da Stone pede como evidência (data, valor, ATK).
class StoneOp {
  StoneOp({
    required this.id,
    required this.at,
    required this.op,
    required this.amountCents,
    required this.ok,
    required this.code,
    this.type,
    this.message,
    this.atk,
    this.authorizationCode,
    this.card,
    this.installments,
    this.canceledAt,
  });

  final String id;

  /// Momento da resposta, em milissegundos (relógio do aparelho).
  final int at;

  /// `payment` | `cancel`.
  final String op;
  final int amountCents;

  /// Aprovada (cobrança) ou concluído (estorno).
  final bool ok;

  /// Código devolvido pela Stone (`0` = aprovada) ou o motivo da falha.
  final String code;

  /// Tipo pedido no deeplink: `CREDIT` | `DEBIT` | `VOUCHER` | `PIX`.
  final String? type;
  final String? message;
  final String? atk;
  final String? authorizationCode;

  /// "MASTERCARD ****2166" — nunca o número do cartão.
  final String? card;
  final int? installments;

  /// Quando a cobrança foi estornada por este app.
  int? canceledAt;

  bool get isPayment => op == 'payment';

  /// Cobrança aprovada, ainda não estornada, com identificador para estornar.
  bool get canRefund => isPayment && ok && atk != null && canceledAt == null;

  String get typeLabel => switch (type) {
    'CREDIT' => 'Crédito',
    'DEBIT' => 'Débito',
    'VOUCHER' => 'Voucher',
    'PIX' => 'Pix',
    _ => 'Cartão',
  };

  Json toJson() => {
    'id': id,
    'at': at,
    'op': op,
    'amount_cents': amountCents,
    'ok': ok,
    'code': code,
    'type': type,
    'message': message,
    'atk': atk,
    'authorization_code': authorizationCode,
    'card': card,
    'installments': installments,
    'canceled_at': canceledAt,
  };

  factory StoneOp.fromJson(Json j) => StoneOp(
    id: asString(j['id']),
    at: asInt(j['at']),
    op: asString(j['op'], 'payment'),
    amountCents: asInt(j['amount_cents']),
    ok: j['ok'] == true,
    code: asString(j['code'], '?'),
    type: asStringOrNull(j['type']),
    message: asStringOrNull(j['message']),
    atk: asStringOrNull(j['atk']),
    authorizationCode: asStringOrNull(j['authorization_code']),
    card: asStringOrNull(j['card']),
    installments: asIntOrNull(j['installments']),
    canceledAt: asIntOrNull(j['canceled_at']),
  );
}

/// Histórico das últimas operações da maquininha, gravado no aparelho.
///
/// Cada operação também sai no log do Android numa linha `MOBIZ_STONE {json}`,
/// que `tool/homologacao.ps1` lê por USB para montar as evidências do Roteiro
/// de Testes da Stone.
class StoneLog extends ChangeNotifier {
  StoneLog(this._store) {
    final raw = _store.getString(_key);
    if (raw == null) return;
    try {
      entries = (jsonDecode(raw) as List).whereType<Map>().map((e) => StoneOp.fromJson(asMap(e))).toList();
    } catch (_) {
      entries = [];
    }
  }

  final LocalStore _store;
  static const _key = 'stone_log';
  static const _max = 100;

  /// Marca das linhas no log do Android.
  static const logTag = 'MOBIZ_STONE';

  /// Mais recente primeiro.
  List<StoneOp> entries = [];

  Future<void> add(StoneOp e) async {
    entries.insert(0, e);
    if (entries.length > _max) entries.removeRange(_max, entries.length);
    // ignore: avoid_print
    print('$logTag ${jsonEncode(e.toJson())}');
    await _save();
    notifyListeners();
  }

  Future<void> payment({
    required int amountCents,
    required bool approved,
    required String code,
    String? type,
    String? message,
    String? atk,
    String? authorizationCode,
    String? card,
    int? installments,
  }) => add(
    StoneOp(
      id: uuidV7(),
      at: DateTime.now().millisecondsSinceEpoch,
      op: 'payment',
      amountCents: amountCents,
      ok: approved,
      code: code,
      type: type,
      message: message,
      atk: atk,
      authorizationCode: authorizationCode,
      card: card,
      installments: installments,
    ),
  );

  /// Registra o estorno e, se concluído, marca a cobrança como estornada.
  Future<void> cancel({required String atk, required int amountCents, required bool success, String? reason}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (success) {
      for (final e in entries.where((e) => e.isPayment && e.atk == atk)) {
        e.canceledAt = now;
      }
    }
    final original = entries.where((e) => e.isPayment && e.atk == atk).firstOrNull;
    await add(
      StoneOp(
        id: uuidV7(),
        at: now,
        op: 'cancel',
        amountCents: amountCents,
        ok: success,
        code: success ? '0' : (reason ?? '?'),
        type: original?.type,
        atk: atk,
        card: original?.card,
      ),
    );
  }

  Future<void> clear() async {
    entries = [];
    await _save();
    notifyListeners();
  }

  Future<void> _save() => _store.setString(_key, jsonEncode([for (final e in entries) e.toJson()]));
}
