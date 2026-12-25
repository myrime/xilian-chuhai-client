import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api_client.dart';
import '../config.dart';
import '../theme.dart';
import 'home_page.dart';

/// 登录 / 注册页（对齐 UI 效果图：左品牌区 + 右登录卡）
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _phoneCtrl = TextEditingController();
  final _pwdCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();

  bool _isRegister = false;
  bool _smsMode = true;
  bool _loading = false;
  bool _sending = false;
  int _cooldown = 0;

  bool _passwordEnabled = true;
  bool _smsEnabled = true;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    try {
      final c = await ApiClient.instance.config();
      if (!mounted) return;
      setState(() {
        _passwordEnabled = c['password_login_enabled'] != false;
        _smsEnabled = c['sms_login_enabled'] != false;
        if (_passwordEnabled && !_smsEnabled) _smsMode = false;
      });
    } catch (_) {}
  }

  Future<void> _sendCode() async {
    final phone = _phoneCtrl.text.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(phone)) {
      _toast('请输入正确的手机号');
      return;
    }
    setState(() => _sending = true);
    try {
      final r = await ApiClient.instance
          .smsCode(phone, _isRegister ? 'register' : 'login');
      if (!mounted) return;
      setState(() {
        _cooldown = (r['cooldown'] as num?)?.toInt() ?? 60;
        _sending = false;
      });
      final dev = r['dev_code'];
      _toast(dev != null ? '验证码已发送（开发模式：$dev）' : '验证码已发送');
      _startCooldown();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _toast(e.toString());
    }
  }

  void _startCooldown() {
    Future.doWhile(() async {
      await Future.delayed(const Duration(seconds: 1));
      if (!mounted) return false;
      setState(() => _cooldown = _cooldown > 0 ? _cooldown - 1 : 0);
      return _cooldown > 0;
    });
  }

  Future<void> _submit() async {
    final phone = _phoneCtrl.text.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(phone)) {
      _toast('请输入正确的手机号');
      return;
    }
    if (_isRegister) {
      if (_codeCtrl.text.trim().isEmpty) {
        _toast('请输入验证码');
        return;
      }
      if (_pwdCtrl.text.isEmpty) {
        _toast('请设置密码（至少 10 位，含字母和数字）');
        return;
      }
    } else if (_smsMode) {
      if (_codeCtrl.text.trim().isEmpty) {
        _toast('请输入验证码');
        return;
      }
    } else if (_pwdCtrl.text.isEmpty) {
      _toast('请输入密码');
      return;
    }

    setState(() => _loading = true);
    try {
      if (_isRegister) {
        await ApiClient.instance
            .register(phone, _codeCtrl.text.trim(), _pwdCtrl.text);
      } else if (_smsMode) {
        await ApiClient.instance.loginSms(phone, _codeCtrl.text.trim());
      } else {
        await ApiClient.instance.loginPassword(phone, _pwdCtrl.text);
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const HomePage()),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast(e.toString());
    }
  }

  /// 打开隐私政策 / 服务条款（跳转 App 服务端 Web 页）
  Future<void> _openLegal(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      _toast('无法打开浏览器');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnackBar(msg));
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width > 760;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0A0A0C), Color(0xFF111827)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: isWide
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const _BrandSection(),
                      const SizedBox(width: 64),
                      SizedBox(width: 380, child: _loginCard()),
                    ],
                  )
                : _loginCard(),
          ),
        ),
      ),
    );
  }

  Widget _loginCard() {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: const Color(0xFF17171C),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _isRegister ? '注册' : '登录 / 注册',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          const Text('手机号验证，无需密码',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
          const SizedBox(height: 24),
          TextField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(
              labelText: '手机号',
              hintText: '138 0013 8000',
              prefixIcon: Icon(Icons.phone_android, color: AppTheme.textMuted),
            ),
          ),
          const SizedBox(height: 14),
          if (_isRegister || !_smsMode)
            TextField(
              controller: _pwdCtrl,
              obscureText: true,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                labelText: _isRegister ? '设置密码（至少10位含字母数字）' : '密码',
                prefixIcon: const Icon(Icons.lock_outline,
                    color: AppTheme.textMuted),
              ),
            ),
          if (_isRegister || _smsMode) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: '验证码',
                      hintText: '6 位短信验证码',
                      prefixIcon:
                          Icon(Icons.sms_outlined, color: AppTheme.textMuted),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed:
                      (_sending || _cooldown > 0) ? null : _sendCode,
                  child: Text(_cooldown > 0 ? '${_cooldown}s' : '获取'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _loading ? null : _submit,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            child: _loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_isRegister ? '注册' : '登录 / 注册'),
          ),
          const SizedBox(height: 10),
          if (!_isRegister && _passwordEnabled && _smsEnabled)
            TextButton(
              onPressed: () => setState(() => _smsMode = !_smsMode),
              child: Text(_smsMode ? '账户密码登录' : '验证码登录',
                  style: const TextStyle(fontSize: 13)),
            ),
          TextButton(
            onPressed: _loading
                ? null
                : () => setState(() {
                      _isRegister = !_isRegister;
                      _smsMode = true;
                    }),
            child: Text(_isRegister ? '已有账号，去登录' : '没有账号，注册',
                style: const TextStyle(fontSize: 13)),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              GestureDetector(
                onTap: () => _openLegal(AppConfig.privacyUrl),
                child: const Text(
                  '隐私政策',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Text('·',
                    style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              ),
              GestureDetector(
                onTap: () => _openLegal(AppConfig.termsUrl),
                child: const Text(
                  '服务条款',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BrandSection extends StatelessWidget {
  const _BrandSection();

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Image.asset('assets/logo.png', width: 52, height: 52),
          const SizedBox(height: 16),
          const Text(
            AppConfig.appName,
            style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            '跨境合规加速通道',
            style: TextStyle(fontSize: 15, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 8),
          const Text(
            '为跨境电商与出海业务提供获客与直播双场景加速，访问留痕可审计。',
            style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 24),
          const Row(
            children: [
              Expanded(child: _FeatureCard(title: '180 天', sub: '访问留痕留存')),
              SizedBox(width: 10),
              Expanded(child: _FeatureCard(title: '多国', sub: '出站国家可选')),
              SizedBox(width: 10),
              Expanded(child: _FeatureCard(title: '合规', sub: '实名与放行审核')),
            ],
          ),
        ],
      ),
    );
  }
}

class _FeatureCard extends StatelessWidget {
  final String title;
  final String sub;

  const _FeatureCard({required this.title, required this.sub});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryLight)),
          const SizedBox(height: 4),
          Text(sub,
              style: const TextStyle(
                  fontSize: 11, color: AppTheme.textSecondary)),
        ],
      ),
    );
  }
}
