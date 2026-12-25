// 配置模板单元测试：验证 Windows / 安卓两种变体的关键差异。
//
// ★ 安卓变体（android: true）：
//   - tun 段换为 VpnService fd 模式（device: Meta / stack: mips /
//     file-descriptor: {{FD}} 占位，真实 fd 由 AndroidKernel.connect 替换）
//   - 去掉 dns.listen（非 root 无法绑定 53 端口，DNS 由 TUN 劫持）
//   - auto-route / auto-detect-interface 关闭（非 root 做不了）
// ★ Windows 变体保持 gvisor + auto-route + dns.listen。

import 'package:flutter_test/flutter_test.dart';
import 'package:xilian_app_client/config_template.dart';

void main() {
  const panelUrl = 'https://admin.laoning.vip';
  const token = 'test-token';
  const secret = 'test-secret';

  group('ConfigTemplate Windows 变体', () {
    test('保留 dns.listen 与 gvisor tun 段', () {
      final t = ConfigTemplate.build(
          panelUrl: panelUrl, subscribeToken: token, secret: secret);
      expect(t, contains('listen: 0.0.0.0:53'));
      expect(t, contains('stack: gvisor'));
      expect(t, contains('auto-route: true'));
      expect(t, isNot(contains('file-descriptor')));
    });
  });

  group('ConfigTemplate 安卓变体', () {
    test('tun 段为 fd 模式且去掉 dns.listen', () {
      final t = ConfigTemplate.build(
          panelUrl: panelUrl,
          subscribeToken: token,
          secret: secret,
          android: true);
      // fd 模式关键字段
      expect(t, contains('device: Meta'));
      expect(t, contains('stack: mips'));
      expect(t, contains('file-descriptor: {{FD}}'));
      expect(t, contains('auto-route: false'));
      expect(t, contains('auto-detect-interface: false'));
      // DNS 劫持仍在（TUN fd 内处理）
      expect(t, contains('tcp://any:53'));
      expect(t, contains('udp://any:53'));
      // 非 root 不绑 53 端口
      expect(t, isNot(contains('listen: 0.0.0.0:53')));
      // 旧 gvisor 段不应残留
      expect(t, isNot(contains('stack: gvisor')));
    });

    test('占位符全部替换（panel/token/secret）', () {
      final t = ConfigTemplate.build(
          panelUrl: panelUrl,
          subscribeToken: token,
          secret: secret,
          android: true);
      expect(t, isNot(contains('{{PANEL_URL}}')));
      expect(t, isNot(contains('{{SUBSCRIBE_TOKEN}}')));
      expect(t, isNot(contains('{{SECRET}}')));
      // {{FD}} 保留给 AndroidKernel.connect 替换真实 fd
      expect(t, contains('{{FD}}'));
    });
  });

  group('ConfigTemplate 直播场景', () {
    test('live 场景把国内直连规则改为走代理', () {
      final t = ConfigTemplate.build(
          panelUrl: panelUrl,
          subscribeToken: token,
          secret: secret,
          scene: 'live');
      expect(t, contains('RULE-SET,Domestic,Proxy'));
      expect(t, contains('RULE-SET,Domestic IPs,Proxy,no-resolve'));
      expect(t, isNot(contains('RULE-SET,Domestic,DIRECT')));
    });
  });
}