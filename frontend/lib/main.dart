import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'screens/homescreen.dart';
import 'screens/login_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: 'https://fallkdawcfitaanpxmfu.supabase.co',
    anonKey:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImZhbGxrZGF3Y2ZpdGFhbnB4bWZ1Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzIwOTY4NjQsImV4cCI6MjA4NzY3Mjg2NH0.wV9fS9uqlWEVV1Kvn7qJNfWh6sC8hIThm2c6kXZD02w',
  );

  runApp(const ProviderScope(child: ConvoyApp()));
}

class ConvoyApp extends StatelessWidget {
  const ConvoyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Convoy Risk Analyzer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0a0e1a),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF10b981),
          brightness: Brightness.dark,
          surface: const Color(0xFF111827),
        ),
        textTheme: GoogleFonts.interTextTheme(
          ThemeData.dark().textTheme,
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: const Color(0xFF111827),
          elevation: 0,
          titleTextStyle: GoogleFonts.rajdhani(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: const Color(0xFF10b981),
            letterSpacing: 2,
          ),
        ),
      ),
      home: const AuthGate(),
    );
  }
}

/// Auth gate widget — shows login screen or home screen based on auth state
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: Supabase.instance.client.auth.onAuthStateChange,
      builder: (context, snapshot) {
        final session = Supabase.instance.client.auth.currentSession;
        if (session != null) {
          return const HomeScreen();
        }
        return const LoginScreen();
      },
    );
  }
}
