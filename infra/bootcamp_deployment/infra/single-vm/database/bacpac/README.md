# Required database input

Place your SQL Server 2016-compatible, data-bearing Caldova `eshop.bacpac`
in this directory, or pass an explicit `-BacpacPath` / `LAB_BACPAC_PATH`.

The database is required and is not distributed with this scenario. BACPAC
files are ignored by Git. There is no sample-data fallback; deployment never
silently replaces an existing database or drops a partial import.
