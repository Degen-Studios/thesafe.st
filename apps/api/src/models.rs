pub mod tokens {
    use sea_orm::entity::prelude::*;

    #[derive(Clone, Debug, PartialEq, DeriveEntityModel)]
    #[sea_orm(table_name = "tokens")]
    pub struct Model {
        #[sea_orm(primary_key, auto_increment = false)]
        pub address: String,
        pub symbol: String,
        pub name: String,
        pub creator_address: String,
        pub deployment_block: i64,
        pub chain_id: i32,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {
        #[sea_orm(has_many = "super::purchase_lots::Entity")]
        PurchaseLots,
    }

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod purchase_lots {
    use sea_orm::entity::prelude::*;

    #[derive(Clone, Debug, PartialEq, DeriveEntityModel)]
    #[sea_orm(table_name = "purchase_lots")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i32,
        pub token_address: String,
        pub owner_address: String,
        pub amount: Decimal, // Maps 1:1 with uint256 scale precision
        pub release_timestamp: i64,
        pub window_end_timestamp: i64,
        pub status: String,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {
        #[sea_orm(
            belongs_to = "super::tokens::Entity",
            from = "Column::TokenAddress",
            to = "super::tokens::Column::Address",
            on_update = "Cascade",
            on_delete = "Cascade"
        )]
        Token,
    }

    impl ActiveModelBehavior for ActiveModel {}
}
