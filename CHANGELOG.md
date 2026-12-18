# Changelog

## 1.0.1

- The default API address is now `https://push.trynabd.com` (the same Nabd service; apps that pass their own address are not affected).

## 1.0.0

- First release: registration, identity-verified login, tags (kept and re-sent until accepted), language, the
  person's own switch, taps and buttons, Live Activity tokens (start and update), and the Notification Service
  Extension (pictures, buttons, badge, delivered receipts).
- Debug builds may use an http endpoint (a Nabd on your own machine); release builds need https.
- The same rules as the Flutter SDK (nabd_flutter 1.4.0): the same tests, plus an end-to-end test against a real
  Nabd server.
