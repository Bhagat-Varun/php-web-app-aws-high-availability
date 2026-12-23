<?php
declare(strict_types=1);

/**
 * ALB health check endpoint.
 * Deliberately does NOT start a PHP session so probes never write DB rows.
 */
require_once __DIR__ . '/src/Metadata.php';

header('Content-Type: application/json; charset=utf-8');

$config = require __DIR__ . '/config.php';

try {
    $pdo = new PDO(
        sprintf('mysql:host=%s;port=%d;dbname=%s;charset=utf8mb4',
            $config['db_host'], (int) $config['db_port'], $config['db_name']),
        $config['db_user'],
        $config['db_password'],
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_TIMEOUT => 2]
    );
    $pdo->query('SELECT 1')->fetchColumn();
    http_response_code(200);
    echo json_encode(array_merge(
        ['status' => 'ok', 'db' => 'ok', 'time' => gmdate('c')],
        Metadata::identity()
    ));
} catch (Throwable $e) {
    http_response_code(503);
    echo json_encode([
        'status' => 'unhealthy',
        'db'     => 'unavailable',
        'time'   => gmdate('c'),
        'error'  => 'database connection failed',
    ]);
}
