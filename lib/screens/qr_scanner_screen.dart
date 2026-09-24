import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

class QRScannerScreen extends StatefulWidget {
  const QRScannerScreen({super.key});

  @override
  State<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends State<QRScannerScreen> {
  MobileScannerController cameraController = MobileScannerController();
  bool isScanned = false;
  String? scannedUrl;

  Future<void> _openUrl(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the document')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          // BISU Header
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned(
                  bottom: 0, left: 0, right: 0,
                  child: Container(
                      height: 3, color: const Color(0xFFFFD700)),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        ClipOval(
                          child: Image.asset(
                            'assets/images/bisu_logo.webp',
                            width: 36,
                            height: 36,
                            fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'BISU Balilihan Campus',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFFD700),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'QR Code Scanner',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.flash_on,
                              color: Colors.white70),
                          onPressed: () =>
                              cameraController.toggleTorch(),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Scanner area
          Expanded(
            child: isScanned
                ? _buildResultScreen()
                : Stack(
              children: [
                // Camera view
                MobileScanner(
                  controller: cameraController,
                  onDetect: (capture) {
                    if (!isScanned) {
                      final barcodes = capture.barcodes;
                      if (barcodes.isNotEmpty) {
                        final url =
                            barcodes.first.rawValue ?? '';
                        if (url.isNotEmpty) {
                          setState(() {
                            isScanned = true;
                            scannedUrl = url;
                          });
                          cameraController.stop();
                        }
                      }
                    }
                  },
                ),

                // Scan overlay
                Center(
                  child: Container(
                    width: 250,
                    height: 250,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: const Color(0xFFFFD700),
                        width: 3,
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Stack(
                      children: [
                        Positioned(
                          top: -2, left: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFFFD700), width: 4),
                                left: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: -2, right: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFFFD700), width: 4),
                                right: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: -2, left: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Color(0xFFFFD700), width: 4),
                                left: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: -2, right: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Color(0xFFFFD700), width: 4),
                                right: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Instructions
                Positioned(
                  bottom: 40, left: 0, right: 0,
                  child: Column(
                    children: [
                      const Icon(
                        Icons.qr_code_scanner,
                        color: Colors.white70,
                        size: 32,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Point camera at BISU Document QR Code',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'The document will open automatically',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultScreen() {
    return Container(
      color: const Color(0xFFF5F6FA),
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.qr_code_2,
              size: 64,
              color: Colors.green,
            ),
          ),
          const SizedBox(height: 24),
          const Text(
            'QR Code Detected!',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: Color(0xFF003087),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Document URL found',
            style: TextStyle(
              fontSize: 14,
              color: Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 32),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Document Link:',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 4),
                Text(
                  scannedUrl ?? '',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF003087),
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton.icon(
              onPressed: () {
                if (scannedUrl != null) _openUrl(scannedUrl!);
              },
              icon: const Icon(Icons.open_in_new),
              label: const Text(
                'OPEN DOCUMENT',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF003087),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed: () {
                setState(() {
                  isScanned = false;
                  scannedUrl = null;
                });
                cameraController.start();
              },
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan Another QR Code'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF003087),
                side: const BorderSide(color: Color(0xFF003087)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    cameraController.dispose();
    super.dispose();
  }
}