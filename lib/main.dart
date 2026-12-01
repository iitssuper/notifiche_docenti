// lib/main.dart
// App "Sostituzioni ITI Falco": registra il telefono del docente per le notifiche push
// e apre la pagina della piattaforma quando si tocca una notifica.

import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'firebase_options.dart'; // creato dal comando: flutterfire configure

// ------------------------------------------------------------------ CONFIGURAZIONE
const urlRegistra = 'https://sostituzionidoc.altervista.org/php/registraTokenPush.php';
const chiaveApp = 'CAMBIA-QUESTA-CHIAVE-CON-UNA-STRINGA-LUNGA-E-CASUALE'; // = PUSH_CHIAVE_APP in push_config.php
const urlPiattaforma = 'https://sostituzionidoc.altervista.org/php/docenti/';

// notifiche ricevute ad app chiusa: Android/iOS le mostrano da soli, qui non serve fare altro
@pragma('vm:entry-point')
Future<void> _gestoreBackground(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  FirebaseMessaging.onBackgroundMessage(_gestoreBackground);
  runApp(const AppSostituzioni());
}

class AppSostituzioni extends StatelessWidget {
  const AppSostituzioni({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sostituzioni ITI Falco',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF4F46E5), useMaterial3: true),
      home: const PaginaPrincipale(),
    );
  }
}

class PaginaPrincipale extends StatefulWidget {
  const PaginaPrincipale({super.key});

  @override
  State<PaginaPrincipale> createState() => _PaginaPrincipaleState();
}

class _PaginaPrincipaleState extends State<PaginaPrincipale> {
  final _email = TextEditingController();
  String? _emailRegistrata;
  String? _token;
  String _stato = '';
  bool _attesa = false;
  String _versioneApp = '';

  @override
  void initState() {
    super.initState();
    _avvio();
  }

  Future<void> _avvio() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _versioneApp = info.version.isNotEmpty ? 'v${info.version}' : 'v1.0.0';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _versioneApp = 'v1.0.0';
        });
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final fm = FirebaseMessaging.instance;
    final token = await fm.getToken();
    debugPrint('TOKEN FCM: $token'); // compare nella console di VS Code con "flutter run"
    setState(() {
      _emailRegistrata = prefs.getString('email');
      _token = token;
    });

    // il token cambia ogni tanto: si comunica di nuovo al server
    fm.onTokenRefresh.listen((nuovo) {
      setState(() => _token = nuovo);
      if (_emailRegistrata != null) _chiamaServer(_emailRegistrata!, nuovo);
    });

    // notifica arrivata con l'app aperta: Android non la mostra da solo, la mostriamo noi
    FirebaseMessaging.onMessage.listen((m) {
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(m.notification?.title ?? 'Notifica'),
          content: Text(m.notification?.body ?? ''),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Chiudi')),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                _apriLink(m.data['link']);
              },
              child: const Text('Apri'),
            ),
          ],
        ),
      );
    });

    // notifica toccata con l'app in background o chiusa: si apre la pagina della piattaforma
    FirebaseMessaging.onMessageOpenedApp.listen((m) => _apriLink(m.data['link']));
    final iniziale = await fm.getInitialMessage();
    if (iniziale != null) _apriLink(iniziale.data['link']);
  }

  Future<void> _apriLink(String? link) async {
    final uri = Uri.parse((link == null || link.isEmpty) ? urlPiattaforma : link);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// POST a registraTokenPush.php; restituisce il messaggio del server
  Future<String> _chiamaServer(String email, String token, {String azione = 'registra'}) async {
    try {
      final r = await http.post(
        Uri.parse(urlRegistra),
        // Altervista rifiuta (403) le richieste che non sembrano di un browser:
        // senza questa intestazione la registrazione non arriva mai al PHP
        headers: {
          'User-Agent': 'Mozilla/5.0 (Linux; Android) SostituzioniITIFalco/1.0',
          'Accept': 'application/json',
        },
        body: {
          'chiave': chiaveApp,
          'email': email.toLowerCase(),
          'token': token,
          'piattaforma': Platform.isIOS ? 'ios' : 'android',
          'azione': azione,
        },
      ).timeout(const Duration(seconds: 20));
      debugPrint('registraTokenPush -> HTTP ${r.statusCode}: ${r.body}');
      final corpo = r.body.length > 300 ? '${r.body.substring(0, 300)}…' : r.body;
      return '${r.statusCode == 200 ? '✔' : '✖'} HTTP ${r.statusCode}\n$corpo';
    } catch (e) {
      return '✖ Connessione non riuscita: $e';
    }
  }

  Future<void> _attiva() async {
    final email = _email.text.trim().toLowerCase();
    if (!email.contains('@')) {
      setState(() => _stato = 'Inserisci la tua email istituzionale.');
      return;
    }
    setState(() => _attesa = true);
    final perm = await FirebaseMessaging.instance.requestPermission(); // Android 13+ e iOS
    if (perm.authorizationStatus == AuthorizationStatus.denied) {
      setState(() {
        _attesa = false;
        _stato = 'Notifiche non consentite: attivale dalle impostazioni del telefono.';
      });
      return;
    }
    final token = _token ?? await FirebaseMessaging.instance.getToken();
    final esito = await _chiamaServer(email, token ?? '');
    final ok = esito.contains('"ok":true');
    if (ok) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('email', email);
    }
    setState(() {
      _attesa = false;
      _stato = esito;
      if (ok) _emailRegistrata = email;
    });
  }

  Future<void> _disattiva() async {
    setState(() => _attesa = true);
    final esito = await _chiamaServer(_emailRegistrata!, _token ?? '', azione: 'rimuovi');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('email');
    setState(() {
      _attesa = false;
      _stato = esito;
      _emailRegistrata = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final attivo = _emailRegistrata != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Sostituzioni ITI Falco')),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 48),
            children: [
              Icon(attivo ? Icons.notifications_active : Icons.notifications_off,
                  size: 72, color: attivo ? Colors.green : Colors.grey),
              const SizedBox(height: 12),
              Text(
                attivo ? 'Notifiche attive per\n$_emailRegistrata' : 'Attiva le notifiche delle sostituzioni',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 24),
              if (!attivo) ...[
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email istituzionale', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _attesa ? null : _attiva,
                  icon: const Icon(Icons.notifications),
                  label: const Text('Attiva notifiche'),
                ),
              ] else ...[
                FilledButton.icon(
                  onPressed: () => _apriLink(null),
                  icon: const Icon(Icons.open_in_browser),
                  label: const Text('Apri la piattaforma'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _attesa ? null : _disattiva,
                  icon: const Icon(Icons.notifications_off),
                  label: const Text('Disattiva su questo telefono'),
                ),
              ],
              const SizedBox(height: 16),
              if (_attesa) const Center(child: CircularProgressIndicator()),
              if (_stato.isNotEmpty) Text(_stato, textAlign: TextAlign.center),
              const SizedBox(height: 32),
              // utile durante le prove: il token si puo' copiare
              ExpansionTile(
                title: const Text('Dati tecnici'),
                children: [
                  SelectableText(_token ?? 'token non disponibile', style: const TextStyle(fontSize: 12)),
                  TextButton.icon(
                    onPressed: _token == null ? null : () => Clipboard.setData(ClipboardData(text: _token!)),
                    icon: const Icon(Icons.copy),
                    label: const Text('Copia token'),
                  ),
                ],
              ),
            ],
          ),
          Positioned(
            right: 16,
            bottom: 12,
            child: IgnorePointer(
              child: SafeArea(
                child: Text(
                  _versioneApp.isNotEmpty ? _versioneApp : 'v1.0.0',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}