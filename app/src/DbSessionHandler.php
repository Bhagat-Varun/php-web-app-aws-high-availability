<?php
declare(strict_types=1);

/**
 * Custom PHP session handler backed by the shared MySQL `sessions` table.
 * Because all EC2 instances point to the same RDS database, a login survives
 * ALB routing to a different instance, ASG scale-out and RDS failover.
 *
 * MySQL GET_LOCK prevents two concurrent requests for the same session ID
 * from clobbering each other's payload.
 */
final class DbSessionHandler implements SessionHandlerInterface
{
    private string $lockName = '';

    public function __construct(private PDO $pdo)
    {
    }

    public function open(string $path, string $name): bool
    {
        return true;
    }

    public function read(string $id): string|false
    {
        $this->lockName = 'phpsess:' . $id;
        $stmt = $this->pdo->prepare('SELECT GET_LOCK(?, 10)');
        $stmt->execute([$this->lockName]);
        $locked = (int) $stmt->fetchColumn();
        if ($locked !== 1) {
            // Could not acquire lock; do not block the request indefinitely.
            $this->lockName = '';
            return '';
        }

        $select = $this->pdo->prepare('SELECT payload FROM sessions WHERE id = ?');
        $select->execute([$id]);
        $payload = $select->fetchColumn();
        if ($payload === false) {
            $insert = $this->pdo->prepare(
                'INSERT IGNORE INTO sessions (id, payload, last_activity) VALUES (?, ?, ?)'
            );
            $insert->execute([$id, '', time()]);
            return '';
        }
        return (string) $payload;
    }

    public function write(string $id, string $data): bool
    {
        $stmt = $this->pdo->prepare(
            'INSERT INTO sessions (id, payload, last_activity) VALUES (?, ?, ?)
             ON DUPLICATE KEY UPDATE payload = ?, last_activity = ?'
        );
        return $stmt->execute([$id, $data, time(), $data, time()]);
    }

    public function destroy(string $id): bool
    {
        $stmt = $this->pdo->prepare('DELETE FROM sessions WHERE id = ?');
        $result = $stmt->execute([$id]);
        $this->releaseLock();
        return $result;
    }

    public function gc(int $max_lifetime): int|false
    {
        $stmt = $this->pdo->prepare(
            'DELETE FROM sessions WHERE last_activity < ? ORDER BY last_activity LIMIT 500'
        );
        $stmt->execute([time() - $max_lifetime]);
        return $stmt->rowCount();
    }

    public function close(): bool
    {
        $this->releaseLock();
        return true;
    }

    private function releaseLock(): void
    {
        if ($this->lockName !== '') {
            $stmt = $this->pdo->prepare('SELECT RELEASE_LOCK(?)');
            $stmt->execute([$this->lockName]);
            $this->lockName = '';
        }
    }
}
