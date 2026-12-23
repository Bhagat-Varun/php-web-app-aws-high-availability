<?php
declare(strict_types=1);

require_once __DIR__ . '/src/bootstrap.php';

/** @var PDO $pdo */
/** @var S3Uploader $s3 */
/** @var array $config */
/** @var array $identity */

function h(string $value): string
{
    return htmlspecialchars($value, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

function csrf_ok(): bool
{
    return hash_equals($_SESSION['csrf_token'] ?? '', (string) ($_POST['csrf_token'] ?? ''));
}

$error = '';
$notice = '';

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    if (!csrf_ok()) {
        http_response_code(403);
        $error = 'Invalid CSRF token. Please reload the page.';
    } else {
        $action = (string) ($_POST['action'] ?? '');

        if ($action === 'login') {
            $user = trim((string) ($_POST['username'] ?? ''));
            $pass = (string) ($_POST['password'] ?? '');
            if ($user === 'admin' && hash_equals((string) $config['admin_password'], $pass)) {
                session_regenerate_id(true);
                $_SESSION['authenticated'] = true;
                $_SESSION['user'] = $user;
                $notice = 'Logged in. Your session is stored in MySQL and shared by all instances.';
            } else {
                http_response_code(401);
                $error = 'Invalid credentials (demo user: admin).';
            }
        } elseif ($action === 'logout') {
            $_SESSION = [];
            if (ini_get('session.use_cookies')) {
                $p = session_get_cookie_params();
                setcookie(session_name(), '', time() - 42000, $p['path'], $p['domain'], (bool) $p['secure'], (bool) $p['httponly']);
            }
            session_destroy();
            header('Location: /');
            exit;
        } elseif (!($_SESSION['authenticated'] ?? false)) {
            http_response_code(401);
            $error = 'Please log in first.';
        } elseif ($action === 'save') {
            $id      = (int) ($_POST['id'] ?? 0);
            $name    = trim((string) ($_POST['name'] ?? ''));
            $email   = trim((string) ($_POST['email'] ?? ''));
            $course  = trim((string) ($_POST['course'] ?? ''));
            $age     = (int) ($_POST['age'] ?? 0);

            if ($name === '' || $email === '' || $course === '' || !filter_var($email, FILTER_VALIDATE_EMAIL) || $age < 1 || $age > 120) {
                http_response_code(422);
                $error = 'Please provide a valid name, email, course and age (1-120).';
            } else {
                try {
                    $oldKey = null;
                    if ($id > 0) {
                        $stmt = $pdo->prepare('SELECT image_key FROM students WHERE id = ?');
                        $stmt->execute([$id]);
                        $oldKey = $stmt->fetchColumn() ?: null;
                    }

                    $new = $s3->upload($_FILES['image'] ?? []);
                    $imageKey = $new[0] ?? $oldKey;

                    if ($id > 0) {
                        $stmt = $pdo->prepare(
                            'UPDATE students SET name = ?, email = ?, course = ?, age = ?, image_key = ? WHERE id = ?'
                        );
                        $stmt->execute([$name, $email, $course, $age, $imageKey, $id]);
                        $notice = 'Student record updated.';
                    } else {
                        $stmt = $pdo->prepare(
                            'INSERT INTO students (name, email, course, age, image_key) VALUES (?, ?, ?, ?, ?)'
                        );
                        $stmt->execute([$name, $email, $course, $age, $imageKey]);
                        $notice = 'Student record created.';
                    }
                    if ($new !== null && $oldKey !== null) {
                        $s3->delete($oldKey);
                    }
                } catch (PDOException $e) {
                    if ((int) $e->getCode() === 23000) {
                        http_response_code(409);
                        $error = 'A student with that email already exists.';
                    } else {
                        http_response_code(500);
                        $error = 'Database error: ' . h($e->getMessage());
                    }
                } catch (Throwable $e) {
                    http_response_code(500);
                    $error = 'Upload error: ' . h($e->getMessage());
                }
            }
        } elseif ($action === 'delete') {
            $id = (int) ($_POST['id'] ?? 0);
            if ($id > 0) {
                $stmt = $pdo->prepare('SELECT image_key FROM students WHERE id = ?');
                $stmt->execute([$id]);
                $key = $stmt->fetchColumn();
                $stmt = $pdo->prepare('DELETE FROM students WHERE id = ?');
                $stmt->execute([$id]);
                if (is_string($key) && $key !== '') {
                    $s3->delete($key);
                }
                $notice = 'Student record deleted.';
            }
        }
    }
}

$students = [];
if ($_SESSION['authenticated'] ?? false) {
    $students = $pdo->query('SELECT id, name, email, course, age, image_key, created_at FROM students ORDER BY id DESC')->fetchAll();
}

$edit = null;
if (($_SESSION['authenticated'] ?? false) && isset($_GET['edit'])) {
    $stmt = $pdo->prepare('SELECT * FROM students WHERE id = ?');
    $stmt->execute([(int) $_GET['edit']]);
    $edit = $stmt->fetch() ?: null;
}
?>
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Student Records — PHP on AWS HA</title>
  <link rel="stylesheet" href="/assets/style.css">
</head>
<body>
<header>
  <div class="container bar">
    <div>
      <h1>Student Records</h1>
      <p class="sub">PHP 8 CRUD · RDS MySQL Multi-AZ · S3 images · DB-backed sessions</p>
    </div>
    <div class="badge">
      <span>Instance <strong><?= h($identity['instance_id']) ?></strong></span>
      <span>AZ <strong><?= h($identity['az']) ?></strong></span>
      <span>Session <strong><?= h(substr(session_id(), 0, 8)) ?>&hellip;</strong></span>
    </div>
  </div>
</header>

<main class="container">
  <?php if ($error !== ''): ?><div class="alert error"><?= h($error) ?></div><?php endif; ?>
  <?php if ($notice !== ''): ?><div class="alert ok"><?= h($notice) ?></div><?php endif; ?>

  <?php if (!($_SESSION['authenticated'] ?? false)): ?>
    <section class="card narrow">
      <h2>Sign in</h2>
      <form method="post">
        <input type="hidden" name="csrf_token" value="<?= h($_SESSION['csrf_token']) ?>">
        <input type="hidden" name="action" value="login">
        <label>Username <input name="username" value="admin" required autocomplete="username"></label>
        <label>Password <input type="password" name="password" required autocomplete="current-password"></label>
        <button type="submit">Log in</button>
      </form>
      <p class="hint">Demo credentials: <code>admin</code> / value of SSM <code>/php-student-app/app/admin-password</code>.</p>
    </section>
  <?php else: ?>
    <div class="bar actions">
      <p>Signed in as <strong><?= h($_SESSION['user']) ?></strong></p>
      <form method="post">
        <input type="hidden" name="csrf_token" value="<?= h($_SESSION['csrf_token']) ?>">
        <input type="hidden" name="action" value="logout">
        <button class="ghost" type="submit">Log out</button>
      </form>
    </div>

    <div class="grid">
      <section class="card">
        <h2><?= $edit ? 'Edit student #' . (int) $edit['id'] : 'Add student' ?></h2>
        <form method="post" enctype="multipart/form-data">
          <input type="hidden" name="csrf_token" value="<?= h($_SESSION['csrf_token']) ?>">
          <input type="hidden" name="action" value="save">
          <input type="hidden" name="id" value="<?= $edit ? (int) $edit['id'] : 0 ?>">
          <label>Full name <input name="name" maxlength="100" value="<?= h((string) ($edit['name'] ?? '')) ?>" required></label>
          <label>Email <input type="email" name="email" maxlength="150" value="<?= h((string) ($edit['email'] ?? '')) ?>" required></label>
          <label>Course <input name="course" maxlength="100" value="<?= h((string) ($edit['course'] ?? '')) ?>" required></label>
          <label>Age <input type="number" name="age" min="1" max="120" value="<?= h((string) ($edit['age'] ?? 18)) ?>" required></label>
          <label>Photo (JPEG/PNG/GIF/WebP, max 5 MB) <input type="file" name="image" accept="image/jpeg,image/png,image/gif,image/webp"></label>
          <button type="submit"><?= $edit ? 'Update record' : 'Create record' ?></button>
          <?php if ($edit): ?><a class="link" href="/">Cancel edit</a><?php endif; ?>
        </form>
      </section>

      <section class="card">
        <h2>Students (<?= count($students) ?>)</h2>
        <?php if (!$students): ?>
          <p class="hint">No records yet. Create one using the form.</p>
        <?php else: ?>
          <table>
            <thead><tr><th>Photo</th><th>Name</th><th>Email</th><th>Course</th><th>Age</th><th>Actions</th></tr></thead>
            <tbody>
            <?php foreach ($students as $s): ?>
              <tr>
                <td>
                  <?php if (!empty($s['image_key'])): ?>
                    <img class="thumb" src="/image.php?key=<?= rawurlencode((string) $s['image_key']) ?>" alt="Photo of <?= h((string) $s['name']) ?>">
                  <?php else: ?><span class="hint">&mdash;</span><?php endif; ?>
                </td>
                <td><?= h((string) $s['name']) ?></td>
                <td><?= h((string) $s['email']) ?></td>
                <td><?= h((string) $s['course']) ?></td>
                <td><?= (int) $s['age'] ?></td>
                <td class="row-actions">
                  <a href="/?edit=<?= (int) $s['id'] ?>">Edit</a>
                  <form method="post" onsubmit="return confirm('Delete this student?')">
                    <input type="hidden" name="csrf_token" value="<?= h($_SESSION['csrf_token']) ?>">
                    <input type="hidden" name="action" value="delete">
                    <input type="hidden" name="id" value="<?= (int) $s['id'] ?>">
                    <button class="danger" type="submit">Delete</button>
                  </form>
                </td>
              </tr>
            <?php endforeach; ?>
            </tbody>
          </table>
        <?php endif; ?>
      </section>
    </div>
  <?php endif; ?>
</main>
</body>
</html>
