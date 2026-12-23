-- =============================================================================
-- PHP Student Records App - MySQL 8.0 schema (ap-south-1)
-- Applied inside database `studentapp` (created by the RDS "Initial database name")
-- Safe to run more than once (idempotent).
-- =============================================================================

CREATE TABLE IF NOT EXISTS students (
    id          INT UNSIGNED NOT NULL AUTO_INCREMENT,
    name        VARCHAR(100) NOT NULL,
    email       VARCHAR(150) NOT NULL,
    course      VARCHAR(100) NOT NULL,
    age         SMALLINT UNSIGNED NOT NULL DEFAULT 18,
    image_key   VARCHAR(255) DEFAULT NULL COMMENT 'S3 object key, e.g. uploads/<uuid>.jpg',
    created_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    UNIQUE KEY uq_students_email (email),
    KEY idx_students_course (course)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Shared PHP sessions: every EC2 instance reads/writes the same table so
-- logging in survives ALB routing to another instance or an ASG replacement.
CREATE TABLE IF NOT EXISTS sessions (
    id            VARCHAR(128) NOT NULL,
    payload       LONGBLOB NOT NULL,
    last_activity INT UNSIGNED NOT NULL,
    PRIMARY KEY (id),
    KEY idx_sessions_last_activity (last_activity)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Optional demo row (uncomment to seed test data)
-- INSERT IGNORE INTO students (name, email, course, age)
-- VALUES ('Ada Lovelace', 'ada@example.com', 'Computer Science', 21);
