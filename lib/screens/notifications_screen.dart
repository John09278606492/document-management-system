import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'retention_notifier.dart';

/// The Document Control Officer's notification inbox — surfaces
/// documents that have newly become overdue or are expiring soon,
/// instead of requiring her to remember to open Retention Alerts.
/// See retention_notifier.dart for how/when these get created.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> notifications = [];
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool recheck = false}) async {
    if (recheck) {
      await RetentionNotifier.checkAndCreateNotifications();
    }
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) {
        setState(() => isLoading = false);
        return;
      }
      final response = await supabase
          .from('notifications')
          .select()
          .eq('user_id', userId)
          .order('created_at', ascending: false);
      setState(() {
        notifications = List<Map<String, dynamic>>.from(response);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _markRead(String id) async {
    try {
      await supabase
          .from('notifications')
          .update({'is_read': true}).eq('id', id);
      setState(() {
        final n = notifications.firstWhere((n) => n['id'] == id);
        n['is_read'] = true;
      });
    } catch (_) {}
  }

  Future<void> _markAllRead() async {
    final unread = notifications.where((n) => n['is_read'] != true).toList();
    if (unread.isEmpty) return;
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return;
    try {
      await supabase
          .from('notifications')
          .update({'is_read': true})
          .eq('user_id', userId)
          .eq('is_read', false);
      setState(() {
        for (final n in notifications) {
          n['is_read'] = true;
        }
      });
    } catch (_) {}
  }

  // Visual language per notification type — retention alerts keep their
  // original red/orange look; the Send to Office + Document Requests
  // types each get their own icon/color so the inbox reads at a glance
  // instead of every non-retention row looking identical.
  (IconData, Color) _styleFor(String? type) {
    switch (type) {
      case 'overdue':
        return (Icons.warning_rounded, const Color(0xFFC62828));
      case 'expiring_soon':
        return (Icons.access_time_rounded, const Color(0xFFE65100));
      case 'document_sent':
        return (Icons.move_to_inbox_rounded, const Color(0xFF1565C0));
      case 'document_opened':
        return (Icons.mark_email_read_rounded, const Color(0xFF1B7A3E));
      case 'document_requested':
        return (Icons.mark_email_unread_rounded, const Color(0xFF00897B));
      case 'request_fulfilled':
        return (Icons.check_circle_rounded, const Color(0xFF1B7A3E));
      default:
        return (Icons.notifications_rounded, const Color(0xFFE65100));
    }
  }

  String _timeAgo(String? createdAt) {
    final date = DateTime.tryParse(createdAt ?? '');
    if (date == null) return '';
    final diff = DateTime.now().difference(date);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 30) return '${diff.inDays}d ago';
    return '${date.month}/${date.day}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final unreadCount =
        notifications.where((n) => n['is_read'] != true).length;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          Container(
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.15,
                    child: Image.asset('assets/images/bisubal.jpg',
                        fit: BoxFit.cover),
                  ),
                ),
                Positioned(
                  bottom: 0, left: 0, right: 0,
                  child: Container(height: 3, color: const Color(0xFFFFD700)),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('BISU Balilihan Campus',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text('Notifications',
                                  style: TextStyle(
                                      fontSize: 15,
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        if (unreadCount > 0)
                          TextButton(
                            onPressed: _markAllRead,
                            child: const Text('Mark all read',
                                style: TextStyle(
                                    color: Color(0xFFFFD700), fontSize: 12)),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: () => _load(recheck: true),
                    child: notifications.isEmpty
                        ? ListView(
                            children: [
                              SizedBox(height: MediaQuery.of(context).size.height * 0.25),
                              Icon(Icons.notifications_none_rounded,
                                  size: 56, color: Colors.grey.shade300),
                              const SizedBox(height: 12),
                              Center(
                                child: Text('No notifications',
                                    style: TextStyle(
                                        color: Colors.grey.shade400,
                                        fontSize: 15)),
                              ),
                              const SizedBox(height: 6),
                              Center(
                                child: Text(
                                    'You\'ll see an alert here when a document\nbecomes overdue or is expiring soon.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        color: Colors.grey.shade400,
                                        fontSize: 12)),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: notifications.length,
                            itemBuilder: (context, index) {
                              final n = notifications[index];
                              final isUnread = n['is_read'] != true;
                              final (icon, color) = _styleFor(n['type']?.toString());

                              return GestureDetector(
                                onTap: () => _markRead(n['id']),
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: isUnread
                                        ? color.withValues(alpha: 0.06)
                                        : Colors.white,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: isUnread
                                            ? color.withValues(alpha: 0.25)
                                            : Colors.grey.shade200),
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Icon(
                                          icon,
                                          color: color,
                                          size: 18,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              n['message'] ?? '',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                height: 1.35,
                                                fontWeight: isUnread
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                                color: const Color(0xFF1A1A1A),
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(_timeAgo(n['created_at']),
                                                style: TextStyle(
                                                    fontSize: 10.5,
                                                    color: Colors.grey.shade500)),
                                          ],
                                        ),
                                      ),
                                      if (isUnread)
                                        Container(
                                          width: 8, height: 8,
                                          margin: const EdgeInsets.only(top: 4),
                                          decoration: BoxDecoration(
                                              color: color, shape: BoxShape.circle),
                                        ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}
