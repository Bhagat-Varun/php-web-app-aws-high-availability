<?php
declare(strict_types=1);

/**
 * Serves a private S3 image through PHP using the EC2 IAM role.
 * The bucket is never public; browser requests stay within the VPC path.
 */
require_once __DIR__ . '/src/S3Uploader.php';

$key = (string) ($_GET['key'] ?? '');
if (!preg_match('#^uploads/[a-f0-9]{32}\.(jpg|png|gif|webp)$#', $key)) {
    http_response_code(400);
    exit('Invalid image key.');
}

$config = require __DIR__ . '/config.php';
$s3 = new S3Uploader($config);
$ext = strtolower(pathinfo($key, PATHINFO_EXTENSION));
$mime = ['jpg' => 'image/jpeg', 'png' => 'image/png', 'gif' => 'image/gif', 'webp' => 'image/webp'][$ext];

try {
    $tmp = $s3->downloadToTempFile($key);
} catch (Throwable $e) {
    error_log('S3 image fetch failed: ' . $e->getMessage());
    http_response_code(404);
    exit('Image not found.');
}

header('Content-Type: ' . $mime);
header('Content-Length: ' . (string) filesize($tmp));
header('Cache-Control: private, max-age=3600');
header('X-Content-Type-Options: nosniff');
readfile($tmp);
@unlink($tmp);
