// apps/api/src/db/entities.rs
//! SeaORM 2.0 entity models aligned 1:1 with infrastructure/init-db.sql.

pub mod protocol_deployments {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "protocol_deployments")]
    pub struct Model {
        #[sea_orm(primary_key, auto_increment = false)]
        pub chain_id: i64,
        pub chain_name: String,
        pub token_factory: String,
        pub sibling_registry: String,
        pub safe_super_hook: String,
        pub platform_treasury: String,
        pub pool_manager: String,
        pub position_manager: String,
        pub v2_factory: String,
        pub v2_router: String,
        pub weth: String,
        pub deployed_at_block: i64,
        pub last_indexed_block: i64,
        pub updated_at: DateTimeWithTimeZone,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod launches {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "launches")]
    pub struct Model {
        #[sea_orm(primary_key, auto_increment = false)]
        pub chain_id: i64,
        #[sea_orm(primary_key, auto_increment = false)]
        pub launch_id: String,
        pub token: String,
        pub name: String,
        pub symbol: String,
        pub curve: String,
        pub lp_adapter: String,
        pub fdc: String,
        pub treasury: String,
        pub boost_vault: String,
        pub governor: String,
        pub deployer: String,
        pub venue: i16,
        pub preset: i16,
        pub lockup_period: i64,
        pub buy_creator_fee_bps: i16,
        pub sell_creator_fee_bps: i16,
        pub graduated: bool,
        pub graduated_at: Option<i64>,
        pub v4_pool_id: Option<String>,
        pub v2_pair: Option<String>,
        pub eth_raised: BigDecimal,
        pub volume_eth: BigDecimal,
        pub trade_count: i64,
        pub deployed_block: i64,
        pub deployed_timestamp: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod external_siblings {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "external_siblings")]
    pub struct Model {
        #[sea_orm(primary_key, auto_increment = false)]
        pub chain_id: i64,
        #[sea_orm(primary_key, auto_increment = false)]
        pub launch_id: String,
        #[sea_orm(primary_key, auto_increment = false)]
        pub external_chain_id: i64,
        pub external_mint: String,
        pub tx_hash: String,
        pub block_number: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod trades {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "trades")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i64,
        pub chain_id: i64,
        pub token: String,
        pub side: String,
        pub trader: String,
        pub eth_amount: BigDecimal,
        pub token_amount: BigDecimal,
        pub impact_bps: i64,
        pub tx_hash: String,
        pub log_index: i64,
        pub block_number: i64,
        pub block_timestamp: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod liquidity_events {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "liquidity_events")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i64,
        pub chain_id: i64,
        pub token: String,
        pub source: String,
        pub event_type: String,
        pub payload: Json,
        pub tx_hash: String,
        pub log_index: i64,
        pub block_number: i64,
        pub block_timestamp: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod boost_events {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "boost_events")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i64,
        pub chain_id: i64,
        pub token: String,
        pub event_type: String,
        pub actor: Option<String>,
        pub epoch_or_quarter: Option<i64>,
        pub amount: Option<BigDecimal>,
        pub payload: Json,
        pub tx_hash: String,
        pub log_index: i64,
        pub block_number: i64,
        pub block_timestamp: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod governance_events {
    use sea_orm::entity::prelude::*;
    use serde::Serialize;

    #[derive(Clone, Debug, PartialEq, Eq, DeriveEntityModel, Serialize)]
    #[sea_orm(table_name = "governance_events")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i64,
        pub chain_id: i64,
        pub token: String,
        pub event_type: String,
        pub proposal_id: Option<i64>,
        pub actor: Option<String>,
        pub payload: Json,
        pub tx_hash: String,
        pub log_index: i64,
        pub block_number: i64,
        pub block_timestamp: i64,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {}

    impl ActiveModelBehavior for ActiveModel {}
}
