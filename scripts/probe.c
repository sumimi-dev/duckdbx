#include "duckdb.h"
#include <stdio.h>

int main(int argc, char **argv) {
    duckdb_database db;
    duckdb_connection con;
    duckdb_result result;
    char statement[1024];
    const char *path = argc > 1 ? argv[1] : "verify.parquet";

    if (duckdb_open(0, &db)) { fprintf(stderr, "open failed\n"); return 1; }
    if (duckdb_connect(db, &con)) { fprintf(stderr, "connect failed\n"); return 2; }

    /* **The Parquet extension is inside** — write a file, read it back. */
    snprintf(statement, sizeof statement,
             "COPY (SELECT 42 AS answer) TO '%s' (FORMAT PARQUET)", path);
    if (duckdb_query(con, statement, &result)) {
        fprintf(stderr, "the parquet write failed: %s\n", duckdb_result_error(&result));
        return 3;
    }
    duckdb_destroy_result(&result);

    snprintf(statement, sizeof statement,
             "SELECT answer FROM read_parquet('%s')", path);
    if (duckdb_query(con, statement, &result)) {
        fprintf(stderr, "the parquet read failed: %s\n", duckdb_result_error(&result));
        return 4;
    }
    if (duckdb_value_int64(&result, 0, 0) != 42) {
        fprintf(stderr, "the answer is not 42\n");
        return 5;
    }
    duckdb_destroy_result(&result);

    /* **The extension that is not inside** — it is downloaded when it is
       needed, and that is the path a box without a network does not take. */
    if (duckdb_query(con, "INSTALL httpfs", &result)) {
        fprintf(stderr, "the httpfs install failed: %s\n", duckdb_result_error(&result));
        return 6;
    }
    duckdb_destroy_result(&result);
    if (duckdb_query(con, "LOAD httpfs", &result)) {
        fprintf(stderr, "the httpfs load failed: %s\n", duckdb_result_error(&result));
        return 7;
    }
    duckdb_destroy_result(&result);

    /* **The extension from a file** — the ability to open a shared library
       and call into it. The path is given by the caller and it is an
       **absolute** one: a name without a slash is looked up in the
       library paths, not in the current directory, and the loader hands
       the name straight to dlopen.

       The file is the official one, so it is signed and it loads without a
       setting that has to be given when the database opens. **No path
       means the extension repository did not answer** — then this check is
       not done, and the probe says so. */
    const char *extension_path = (argc > 2 && argv[2][0] != '\0') ? argv[2] : NULL;
    if (extension_path) {
        FILE *extension_file = fopen(extension_path, "rb");
        if (!extension_file) {
            fprintf(stderr, "the extension file is not there: %s\n", extension_path);
            return 9;
        }
        fclose(extension_file);
        char statement[2048];
        snprintf(statement, sizeof statement, "LOAD '%s'", extension_path);
        if (duckdb_query(con, statement, &result)) {
            fprintf(stderr, "the extension load failed: %s\n", duckdb_result_error(&result));
            return 8;
        }
        duckdb_destroy_result(&result);
        printf("the extension from the file loaded\n");
    } else {
        printf("there is no extension file here — that check was not done\n");
    }

    printf("the package works\n");
    duckdb_disconnect(&con);
    duckdb_close(&db);
    return 0;
}
