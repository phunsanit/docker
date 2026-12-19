<?php
/**
 * The base configuration for WordPress
 *
 * The wp-config.php creation script uses this file during the installation.
 * You don't have to use the website, you can copy this file to "wp-config.php"
 * and fill in the values.
 *
 * This file contains the following configurations:
 *
 * * Database settings
 * * Secret keys
 * * Database table prefix
 * * ABSPATH
 *
 * @link https://developer.wordpress.org/advanced-administration/wordpress/wp-config/
 *
 * @package WordPress
 */

// ** Database settings - You can get this info from your web host ** //
/** The name of the database for WordPress */
define( 'DB_NAME', 'app_db' );

/** Database username */
define( 'DB_USER', 'QQbPM5nzBuXQ' );

/** Database password */
define( 'DB_PASSWORD', 'ggzhUNbNTkcX' );

/** Database hostname */
define( 'DB_HOST', 'db_mariadb_13.0.2:3306' );

/** Database charset to use in creating database tables. */
define( 'DB_CHARSET', 'utf8mb4' );

/** The database collate type. Don't change this if in doubt. */
define( 'DB_COLLATE', '' );

/**#@+
 * Authentication unique keys and salts.
 *
 * Change these to different unique phrases! You can generate these using
 * the {@link https://api.wordpress.org/secret-key/1.1/salt/ WordPress.org secret-key service}.
 *
 * You can change these at any point in time to invalidate all existing cookies.
 * This will force all users to have to log in again.
 *
 * @since 2.6.0
 */
define( 'AUTH_KEY',         'RfjInGT92$BalDakbz:@9e-SAMa.:_6uc#*$+in_G$@-6^mx0-%+?Pyd.XyYAAIU' );
define( 'SECURE_AUTH_KEY',  '^eZWUUCr2qXtf=#i~anT-VG3~Z!2*5*jpAx#vMJYLk79HB~=p=mWLoO*m0SYnP4;' );
define( 'LOGGED_IN_KEY',    'Wt3CjZ3fW6FrnWo-*MK=lVjwFo04LeWqo4F_7L76@i%hQ1mYZ%IdQKNKPM;x&WU-' );
define( 'NONCE_KEY',        'uFztDsa%!pCRO.P8v7~~6=bkJGV^kW#sv.vrq:Ejm_oCuom1YHzcYN=HT&3$fiL-' );
define( 'AUTH_SALT',        'dWnn_yGR1Vd_DxulZUGaVl^JW2_FA9i3$D:fSfJuKI;:e&na6koxQ4@QQ=fc?G8^' );
define( 'SECURE_AUTH_SALT', 'IV@ykim^k+B^2IF$yymq3GzJd7S$cx6!Zjr:OfazFQb*F9.lW~DZF0$j_^HCg%zw' );
define( 'LOGGED_IN_SALT',   'b_V&v3peoihp9dq:3;A~%05UgK9:yc#YQuulX09vz4D!X.8Alc*t;Y;e5#39Khwu' );
define( 'NONCE_SALT',       'm%X4jlto@IaGK4o#5S1Ep8.2P!mj;EplbmpFoA4&$WfdBr8dFc!i-nVB7eK&u?=r' );

/**#@-*/

/**
 * WordPress database table prefix.
 *
 * You can have multiple installations in one database if you give each
 * a unique prefix. Only numbers, letters, and underscores please!
 *
 * At the installation time, database tables are created with the specified prefix.
 * Changing this value after WordPress is installed will make your site think
 * it has not been installed.
 *
 * @link https://developer.wordpress.org/advanced-administration/wordpress/wp-config/#table-prefix
 */
$table_prefix = 'wp712_';

/**
 * For developers: WordPress debugging mode.
 *
 * Change this to true to enable the display of notices during development.
 * It is strongly recommended that plugin and theme developers use WP_DEBUG
 * in their development environments.
 *
 * For information on other constants that can be used for debugging,
 * visit the documentation.
 *
 * @link https://developer.wordpress.org/advanced-administration/debug/debug-wordpress/
 */
define( 'WP_DEBUG', true );

/* Add any custom values between this line and the "stop editing" line. */



/* That's all, stop editing! Happy publishing. */

/** Absolute path to the WordPress directory. */
if ( ! defined( 'ABSPATH' ) ) {
	define( 'ABSPATH', __DIR__ . '/' );
}

/** Sets up WordPress vars and included files. */
require_once ABSPATH . 'wp-settings.php';
