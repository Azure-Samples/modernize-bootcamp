# Lab 05: Database Modernization Bootcamp

> [!NOTE] This lab requires additional Azure resources to be deployed.   
>
> - Azure Database Migration Service
>
> 
> They must follow a certain naming convention.  All resources you create must end with i.e. have a suffix @lab.LabInstance.Id.  Failing to do so, will block you from creating those Azure resources.
>
> - DMS: `caldova-lab05-sqlmig-@lab.LabInstance.Id`
> 
> <b>All resources created for this lab must be deployed in the same region and resource group where Azure SQLDB Hyperscale is provisioned.</b> 
>


An Azure policy in place enforces a certain naming convention for these resources.

## SQL Server to Azure SQL Database — Student Migration Challenges

**Scenario:** Migrate the eShop database from SQL Server on VM to Azure SQL Database by using Azure Database Migration Service (DMS).

Now that the application is upgraded and moved to Azure PaaS services, it is time to modernize and migrate the database. 

***Security rule:*** *Never expose passwords, storage keys, SAS tokens, or connection strings in screenshots or submissions..*

Learning objectives

Students will learn to:

* Gather information about a SQL server database.
* Learn about different authentication mechanisms in SQL server.
* Learn about different types of backups and migration techniques.
* Run an assessment of the source SQL Server database, analyze the report.
* Create Azure Data Migration Service (DMS)
* Run DMS online migration to SQL MI and verify migration. 

## Challenge 1 — Validate the source database

### Student tasks

1. Open SQL Server Management Studio from the task bar. It would have pre-populated login to the source database.
2. Connect to the local SQL Server using "sa" SQL login given to you.
3. Right click on the server and click on "New Query".
4. Execute the following SQL.

```sql
Use master;
select @@version ;
```
5. Right click on database eshop and click on properties to determine database size, collation, disk file name and size of database files and "recovery mode", as shown.

[![this](./images/Challenge_1_db_properties.png)](./images/Challenge_1_db_properties.png)

6. Note the "page" names displayed when checking on database "properties" section. The "page" list will be different for SQL Managed Instance that we will migrate to, later.
7. From the "Files" section, note down the data files and transaction log file name.
8. You connected to the SQL server using SQL authentication. What are other ways to authenticate to a SQL server?
9. (Research on this) What is a logical and physical backup of SQL database ?
10. (Research on this) different type of recovery modes for SQL database.


## Success criteria

* SSMS connects to the source instance.
* The student records the source version, edition, size etc.
* You can explain at least four different authentication mechanisms and show at least two ways to connect.
* You understand that logical backup (.bacpac) is an export of data structure and data that can be moved across OS/versions of SQL. It is also a point-in-time backup. Under the hood, a .bacpac file is simply a compressed ZIP package containing JSON/XML metadata definition files and data
* A physical backup (.bak) by contrast is page-by-page physical copy of files. Along with transaction log backups, a physical backup can be used to restore database with minimal data loss - as you will do in this lab later.
* You can explain recovery model and different types of backups.

## Challege 2 - Create the target Azure SQL Database

> [Note] -------------------------------------------------------
>
>  * This challange needs to run on a machine that has access to your azure subscription. 
> * From an Azure VM you may not be able to log into your own subscription or email so it is preferred that you do this on your own computer.
> * Some of the commands given here use bash commands (like "read") , that you can run on WSL2 Linux or Mac or Azure cloud shell. 


1. ### Launch cloud shell. 

Run this from your command line - Windows Powershell or WSL2 command line, or Mac terminal. Alternately you can also launch cloud shell from the azure portal.

```bash
az login
```

2. ### Set to your subscription (if not already set)

If your login did not take you to the correct subscription, set to the subscription you need

```bash
az account set --subscription <subscription_id>
```

3. The first resource we need is an Azure SQL logical server. Most internal Microsoft subscriptions require that this server be created with Entra-id only authentication. Your microsoft alias email will be the admin first, then we will add a SQL authentication login. First we need to find out your email and entra id login id.

```bash
email=`az ad signed-in-user show --query mail -o tsv`
eid=`az ad signed-in-user show --query id -o tsv`
```

We need to know the resource group and the location where you want your Azure SQL logical server to be created.

```bash
read -r -p "Enter resource group: " rg
read -r -p "Enter azure region: " loc
read -r -p "Enter a unique name for Logical SQL Server: " servername
```
Now we can create the server

```bash
az sql server create -g "$rg" -n $servername --location "$loc" \
  --minimal-tls-version "1.2" --enable-public-network true \
  --enable-ad-only-auth --external-admin-principal-type User \
  --external-admin-name "$email" --external-admin-sid "$eid" \
  --tags securityControl=Ignore
```

If you are running these commands from your command shell as opposed to azure cloud shell, you need to add a firewall rule so you can connect to the SQL server.

```bash
my_public_ip=`curl -4 -fs  https://ifconfig.me`
az sql server firewall-rule create -g "$rg" -s "$servername" -n "allow_on_prem"  --start-ip-address "$my_public_ip" --end-ip-address "$my_public_ip"
```
Now you can connect to the SQL server using any client tool like SSMS. SSMS is Microsoft’s SQL Server Management Studio, a 64-bit graphical tool for managing, developing, and administering SQL Server and Azure databases. The app icon looks like this:

 ![SSMS](./images/ssms_22.png)

Since your SQL server onlu allows "AAD" authentication, you can connect to it that way.
Launch SSMS and click on "connect" and then on "database engine".

Under "Connect", follow browse --> Azure and then as this picture shows, find your SQL server.
Remember to use the right email, tenant, subscription and "Microsoft Entra MFA" as authentication option. Also check the icon next to "Trust Server Certificate"

![SSMS_Connecting_to_SQL_Server](./images/SSMS_Connect_Azure_SQLDB_MFA.png)

You will notice that there is only a single database - "master" listed there.

Now we will use more CLI commands, first we will create a serverless, 2 vcore Gen5 sql database called "shop" in that sqlserer in hyperscale tier.

```bash
az sql db create -g "$rg" -s "$servername" -n "eshop" \
  --edition Hyperscale --compute-model Serverless --family Gen5 --capacity 2
```
We can connect, create database - all fine. However, in order to migrate our on-premises database to azure, we will use an azure service called DMS - Data Migration Service.

DMS cannot use aad-only authentication. It requires SQL authentication. We need to get the SQL username and password.

But also, we need to disable "aad-only" authentication - so SQL login can work.

```bash
az sql server ad-only-auth disable -g "$rg" -n "$servername" -o none
```

Finally, we should retrieve the SQL login. Azure automatically created it when the service was created.

```bash
sqladmin=`az sql server show -g "$rg" -n "$servername" --query administratorLogin -o tsv`
echo "Your SQL admin user is: " $sqladmin
```

And now we can set a password for this login

```bash
read -r -s -p "Enter the password you want for SQL Admin user: " sqlpw
echo
```

We are ready to set the password now as shown below.

```bash
az sql server update -g "$rg" -n "$servername" --admin-password "$sqlpw" -o none
```

Verify connecting to the SQL server using the password. Launch SSMS but connect using the "SQL Server Authentication" Method as shown here.

![SSMS_Connecting_to_SQL_Server](./images/SSMS_Connect_Azure_SQLDB_PW.png)


## Challenge 3 — Pre-migration assessment of the source database 



### Student tasks

1. ### Using SSMS, connect to the SQL Server 2016  that resides on a VM in this lab environment. The connection to "on-premises" SQL server is preconfigured in the lab. Right click on the server and choose "Migrate SQL Server".

 ![SSMS2](./images/Challenge_2_assessment_launch_1.png)


2. #### Do not Migrate or Upgrade the database.

Run a "Migration readiness assessment". An html file will open in your browser once the assessment completes. This is the report.

 ![SSMS](./images/Challenge_2_assessment_launch_2.png)

3. ### Investigate the report. Find out compatibility issues with different SQL targets. 

![Assessment](./images/Challenge_2_assessment_full_report.png)


## Challenge 4 — Create Azure Data Migration Services (DMS) and Install Integration Runtime

In this part of the lab you will create the necessary Azure resources to perform the migration. Deploy the resources in the same region that Azure SQL MI is deployed.  You will:

- Create a resource provider (if it does not exist) in the subscription for DMS.
- Deploy an Azure Database Migration Service (DMS) to migrate the database.


### Student tasks

#### <u>Special Note:</u> 👉👉 The DMS needs to be in the same region and resource group as the target SQL DB


#### 1. Registr for DMS resource provider

We will register your subscription to use DMS if you have never created it. From command line bash or azure cloud bash run

```bash
az provider register --namespace Microsoft.DataMigration --wait
```
Once registered, we can now create a dms service 

#### 2. Create the DMS service


```bash
read -r -p "Enter the name of the Data Migration Service you want to create: " dms
az datamigration sql-service create -g "$rg" -n "$dms" --location "$loc"
```

After the DMS is created, get either of the two autentication keys.

#### 3. Get a key for DMS  - save it

>Note -> Remember to save it in as a note. You need it in the next challenge.

```bash
az datamigration sql-service list-auth-key -g "$rg" -n "$dms" --query authKey1 -o tsv
```


#### 4. Install Self-hosted Integration Runtime ( SHIR ) on the lab VM 

To migrate a SQL server database to Azure SQLDB Hyperscale, you need to have 
a process called <b>Integration Runtime</b>. This process will copy the data in tables over to azure. We will call it Self-hosted IR ( SHIR )

👉 On your "on-premises" Lab VM, download SHIR from [here](https://www.microsoft.com/en-us/download/details.aspx?id=39717).

Double-click the installer to start installation of SHIR

![images](./images/IR_Install_1.png)

Next, when the installer asks for location, accept the default location.

![images](./images/IR_Install_2_location.png)

When it says that IR setups is complete, at the next screen you will need the key you copied for your DMS Service. 

![images](./images/IR_Install_3.png)

When you click on the finish ☝️ button above, you will see a window pop up as shown below 👇. Copy the registration key for the DMS service here. This allows the DMS to connect to the Azur DMS service.

![images](./images/IR_Install_4_registration.png)

Once you register with the key, after a few seconds, the SHIR, with the VM name shown here as the node itself where you are installing this, as an SHIR node name. 

It does not matter if you check the box next to remote control of the IR. 

![images](./images/IR_Install_5_intitialization.png)

Now that you connected the DMS to an SHIR that will hekp you copy data, confirm using azure cli that your SHIR is ready to go. In this query, the name of the lab vm will show as the result.

```bash
az datamigration sql-service   list-integration-runtime-metric  -g $rg --name $dms --query "nodes[0].nodeName" -o tsv
```

## Success criteria

- Resource provider is registered for data migrations.
- DMS is deployed in the same region and resource group as SQL MI.
- SHIR is connected to your DMS service



## Challenge 4 — Offline Migration from on-premises SQL Server to SQL Managed Instance

In this challenge you will perform an offline data migration to Azure SQLDB service. 

> Note -------------------
>
>You already created the "eshop" database earlier, here you will move the database objects there.
> You will log into azure from your computer

### Student tasks


### . Migrate the database online using DMS

1. Navigate to the Azure portal to the DMS service created earlier.  Select "New Migration".

![image](./images/DMS_1_Start_migration.png)

2. On the next screen choose migration scenario carefully. From SQL Server to Azure SQLDB like this. Click "Select"


![image](./images/DMS_2_Select_migration_scenario.png)

3. Here, under "source details", click no and enter source as Virtual Machine, and leave everything as as and choose a unique name for a Sqlserver.

> Note: This sql server instance is only for tracking migration internally, you will not use it. In case you re-run this migration you create another sql server.

![image](./images/DMS_3_source_details.png)

4. In the next page for "Connect to source SQL Server", enter the source SQL server name or IP address, and the username and passsword for sa user like this.

>[Note] - Since this migration takes place using the SHIR you installed on the VM. you can enter the VM name here or its internal IP address. 
> 
> SQL authentication is nornally used, but since SHIR is installed on the same vm, you can also use Windows authentication - username as VM\user and password as your VM password.
>
> It may take upto a minute to connect.

![image](./images/DMS_4_Migration_Connect_Source.png)

6. In the next screen, choose the database that  you want to migrate - <b>eshop</b>

7. Next, you will be at the "Connect to target Azure SQL Database" page. Choose your subscription where the on-premises SQL server resides, its resource group, servername. Your SQL Admin username should be already populated for the SQL server. Type the password you set earlier in challenge 2.

![image](./images/DMS_5_Connect_to_Azure_Target.png)


8. You already selected eshop as the source database. So in the next page, choose the target database - this is your <b>eshop</b> database that you created on the target server in challenge 2. 

9. In the "Select database tables to migrate" page, make sure to check <u>"Select all tables"</u> and check the box next to <u>"Migrate missing schema" </u>

>[Note] ----
>
> This offline migration is not using a database backup ( ".bak" file ) stored in azure blob or some storage. 
>
>Instead, it is using SHIR on your "on-premises" VM to migrate database objects, and data. Hence you specify the tables to copy.
>
> For more details on what the "Migrate missing schema" does, refer to the doc [page](https://learn.microsoft.com/en-us/data-migration/sql-server/database/database-migration-service#start-a-new-migration)


![image](./images/DMS_6_Select_tables_to_migrate.png) 

10. The database migration summary page confirms all the settings you entered in the DMS for migration.

Once you start the migration, it takes you back to the overview page of DMS. 

> [Note]
>
>The migration takes a few minutes and if it does not say completed after few minutes, hit the refresh button

11. Once them migration says succeeded as shown below, you can proceed to connect to the target database and verify tables, data.
Launch SSMS tool to connect to the database eshop

![SSMS_Connecting_to_SQL_Server](./images/DMS_Post_Migration_SSMS_verification.png)

Expand "eshop" database to see the tables that you got copied over.

You can right click on any "dbo.Product" table and "select top 1000 tables" - there are only 509 rows.

<b>Congratulations - you have migrated to Azure SQL.</b>

Now let us create an entra-id user for the application to connect to it. The application identity is `app_id`.

- Launch SSMS to connect to `master` database in SQLDB.  You will

- Create a login in the master database. 

```sql
CREATE LOGIN [app_id@microsoft.com] FROM EXTERNAL PROVIDER;
```
 
- Next launch SSMS to connect to `eshop` databse

- In eshop database create  a user from that login
- Give that user read and write access to the eshop database

```sql
CREATE USER [app_id@microsoft.com]
    FROM LOGIN [app_id@microsoft.com];
 
ALTER ROLE db_datareader ADD MEMBER [app_id@microsoft.com];
ALTER ROLE db_datawriter ADD MEMBER [app_id@microsoft.com];
```



